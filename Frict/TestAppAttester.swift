#if DEBUG && targetEnvironment(simulator)
  import CryptoKit
  import Foundation

  /// The simulator has no App Attest. Debug simulator builds emulate it with software keys
  /// under a CA of their own, which frict-server refuses because it is not Apple's: only this
  /// guard's builds can reach it.
  @MainActor func platformAttester() -> any AppAttester {
    TestAppAttester(appID: "SIMULATOR.app.frict.ios")
  }

  /// A CA certificate, its subject Name (DER) and its key.
  struct TestCA {
    let certificate: Data
    let subject: Data
    let key: P256.Signing.PrivateKey

    /// A new self-signed CA.
    static func generated() throws -> TestCA {
      let key = P256.Signing.PrivateKey()
      let name = commonName("Frict simulator App Attest CA")
      let certificate = try testCertificate(
        issuer: name, subject: name, publicKey: key.publicKey, signer: key,
        extensions: [caBasicConstraints, caKeyUsage])
      return TestCA(certificate: certificate, subject: name, key: key)
    }
  }

  /// App Attest's objects as Apple's "Validating apps that connect to your server" describes
  /// them: an attestation whose credential certificate, issued by `ca`, holds the nonce, and
  /// assertions signed over SHA256(authenticatorData ‖ clientDataHash). With no `ca`, it
  /// makes one at the first attestation.
  final class TestAppAttester: AppAttester {
    private(set) var ca: TestCA?
    let appID: String
    private var keys: [String: (key: P256.Signing.PrivateKey, counter: UInt32)] = [:]

    init(ca: TestCA? = nil, appID: String) {
      self.ca = ca
      self.appID = appID
    }

    func generateKey() async throws -> String {
      let key = P256.Signing.PrivateKey()
      let keyID = sha256(key.publicKey.x963Representation).base64EncodedString()
      keys[keyID] = (key, 0)
      return keyID
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
      guard let key = keys[keyID]?.key, let rawKeyID = Data(base64Encoded: keyID) else {
        throw AppAttestError.badKeyID(keyID)
      }
      let point = key.publicKey.x963Representation
      let coseKey = cborMap([
        (cborUInt(1), cborUInt(2)),  // kty EC2
        (cborUInt(3), cborNegative(-7)),  // alg ES256
        (cborNegative(-1), cborUInt(1)),  // crv P-256
        (cborNegative(-2), cborBytes(point[1..<33])),
        (cborNegative(-3), cborBytes(point[33..<65])),
      ])
      var authData = sha256(Data(appID.utf8))
      authData.append(0x40)  // AT: attested credential data
      authData += bigEndian(UInt32(0))
      authData += Data("appattest".utf8) + Data(count: 7)  // production aaguid
      authData += bigEndian(UInt16(rawKeyID.count))
      authData += rawKeyID
      authData += coseKey
      let nonce = sha256(authData + clientDataHash)
      let ca = try self.ca ?? TestCA.generated()
      self.ca = ca
      let credential = try testCertificate(
        issuer: ca.subject, subject: commonName("Frict simulator App Attest key"),
        publicKey: key.publicKey, signer: ca.key, extensions: [nonceExtension(nonce)])
      return cborMap([
        (cborText("fmt"), cborText("apple-appattest")),
        (
          cborText("attStmt"),
          cborMap([
            (cborText("x5c"), cborArray([cborBytes(credential), cborBytes(ca.certificate)])),
            (cborText("receipt"), cborBytes(Data("simulator receipt".utf8))),
          ])
        ),
        (cborText("authData"), cborBytes(authData)),
      ])
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
      guard let entry = keys[keyID] else { throw AppAttestError.badKeyID(keyID) }
      let counter = entry.counter + 1
      keys[keyID] = (entry.key, counter)
      var authData = sha256(Data(appID.utf8))
      authData.append(0x00)
      authData += bigEndian(counter)
      let nonce = sha256(authData + clientDataHash)
      let signature = try entry.key.signature(for: nonce).derRepresentation
      return cborMap([
        (cborText("signature"), cborBytes(signature)),
        (cborText("authenticatorData"), cborBytes(authData)),
      ])
    }
  }

  private func bigEndian<T: FixedWidthInteger>(_ n: T) -> Data {
    withUnsafeBytes(of: n.bigEndian) { Data($0) }
  }

  // CBOR (RFC 8949), definite lengths only.

  private func cborHead(_ major: UInt8, _ n: UInt64) -> Data {
    switch n {
    case ..<24: Data([major << 5 | UInt8(n)])
    case ...0xff: Data([major << 5 | 24, UInt8(n)])
    case ...0xffff: Data([major << 5 | 25]) + bigEndian(UInt16(n))
    case ...0xffff_ffff: Data([major << 5 | 26]) + bigEndian(UInt32(n))
    default: Data([major << 5 | 27]) + bigEndian(n)
    }
  }

  private func cborUInt(_ n: UInt64) -> Data { cborHead(0, n) }
  private func cborNegative(_ n: Int64) -> Data { cborHead(1, UInt64(-1 - n)) }
  private func cborBytes(_ b: Data) -> Data { cborHead(2, UInt64(b.count)) + b }
  private func cborText(_ s: String) -> Data { cborHead(3, UInt64(s.utf8.count)) + Data(s.utf8) }
  private func cborArray(_ items: [Data]) -> Data {
    items.reduce(cborHead(4, UInt64(items.count)), +)
  }
  private func cborMap(_ pairs: [(Data, Data)]) -> Data {
    pairs.reduce(cborHead(5, UInt64(pairs.count))) { $0 + $1.0 + $1.1 }
  }

  // DER (X.690), enough for an X.509 v3 certificate with ECDSA P-256.

  private func der(_ tag: UInt8, _ content: Data) -> Data {
    let n = content.count
    let length: Data =
      n < 0x80
      ? Data([UInt8(n)])
      : {
        let bytes = bigEndian(UInt32(n)).drop { $0 == 0 }
        return Data([0x80 | UInt8(bytes.count)]) + bytes
      }()
    return Data([tag]) + length + content
  }

  private func sequence(_ items: Data...) -> Data { der(0x30, items.reduce(Data(), +)) }

  private func oid(_ arcs: [UInt64]) -> Data {
    var body = Data([UInt8(arcs[0] * 40 + arcs[1])])
    for arc in arcs.dropFirst(2) {
      var chunk = [UInt8(arc & 0x7f)]
      var rest = arc >> 7
      while rest > 0 {
        chunk.insert(UInt8(rest & 0x7f) | 0x80, at: 0)
        rest >>= 7
      }
      body += chunk
    }
    return der(0x06, body)
  }

  private let ecdsaWithSHA256 = sequence(oid([1, 2, 840, 10045, 4, 3, 2]))
  private let derTrue = der(0x01, Data([0xff]))

  private func commonName(_ cn: String) -> Data {
    sequence(der(0x31, sequence(oid([2, 5, 4, 3]), der(0x0c, Data(cn.utf8)))))
  }

  private func extensionField(_ id: [UInt64], critical: Bool, _ value: Data) -> Data {
    sequence(oid(id), critical ? derTrue : Data(), der(0x04, value))
  }

  private let caBasicConstraints = extensionField(
    [2, 5, 29, 19], critical: true, sequence(derTrue))
  // keyCertSign: bit 5, so 2 unused bits in 0b0000_0100.
  private let caKeyUsage = extensionField(
    [2, 5, 29, 15], critical: true, der(0x03, Data([0x02, 0x04])))

  /// App Attest's nonce extension: SEQUENCE { [1] EXPLICIT OCTET STRING nonce }.
  private func nonceExtension(_ nonce: Data) -> Data {
    extensionField(
      [1, 2, 840, 113635, 100, 8, 2], critical: false, sequence(der(0xa1, der(0x04, nonce))))
  }

  private func testCertificate(
    issuer: Data, subject: Data, publicKey: P256.Signing.PublicKey,
    signer: P256.Signing.PrivateKey, extensions: [Data]
  ) throws -> Data {
    let serial = der(0x02, Data([0x01]) + Data((0..<15).map { _ in UInt8.random(in: 0...255) }))
    let tbs = sequence(
      der(0xa0, der(0x02, Data([0x02]))),  // v3
      serial,
      ecdsaWithSHA256,
      issuer,
      sequence(der(0x17, Data("200101000000Z".utf8)), der(0x17, Data("491231235959Z".utf8))),
      subject,
      publicKey.derRepresentation,
      der(0xa3, sequence(extensions.reduce(Data(), +)))
    )
    let signature = try signer.signature(for: tbs).derRepresentation
    return sequence(tbs, ecdsaWithSHA256, der(0x03, Data([0x00]) + signature))
  }
#endif
