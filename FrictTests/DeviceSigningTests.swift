import CryptoKit
import Security
import XCTest

@testable import Frict

/// Vectors made by frict-server's own code: see scripts/gen-signing-vectors.sh.
final class DeviceSigningTests: XCTestCase {
  struct Vector: Decodable {
    let name: String
    let userID: String
    let unixSeconds: Int64
    let path: String
    let body: String
    let signedBytes: String
    let authorization: String

    enum CodingKeys: String, CodingKey {
      case name, path, body, authorization
      case userID = "user_id"
      case unixSeconds = "unix_seconds"
      case signedBytes = "signed_bytes"
    }

    var bodyData: Data { Data(body.utf8) }
    var signedData: Data { Data(base64Encoded: signedBytes)! }
    var signature: Data { base64URLDecoded(String(authorization.split(separator: ":").last!)) }
    var headerPrefix: String { "Frict-P256 \(userID):\(unixSeconds):" }

    func sign(_ signer: Signer) throws -> String {
      try Frict.authorization(
        signer: signer, userID: userID, unixSeconds: unixSeconds, path: path, body: bodyData)
    }

    func ourSignedBytes() -> Data {
      Frict.signedBytes(userID: userID, unixSeconds: unixSeconds, path: path, body: bodyData)
    }
  }

  struct VectorFile: Decodable {
    let privateKeyPKCS8: String
    let publicKeySPKI: String
    let vectors: [Vector]

    enum CodingKeys: String, CodingKey {
      case vectors
      case privateKeyPKCS8 = "private_key_pkcs8"
      case publicKeySPKI = "public_key_spki"
    }
  }

  var file: VectorFile!
  var privateKey: P256.Signing.PrivateKey!
  var publicKey: P256.Signing.PublicKey!

  override func setUpWithError() throws {
    let url = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "signing-vectors", withExtension: "json"))
    file = try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: url))
    XCTAssertFalse(file.vectors.isEmpty)
    privateKey = try P256.Signing.PrivateKey(
      derRepresentation: XCTUnwrap(Data(base64Encoded: file.privateKeyPKCS8)))
    publicKey = try P256.Signing.PublicKey(
      derRepresentation: XCTUnwrap(Data(base64Encoded: file.publicKeySPKI)))
  }

  func testSignedBytesMatchServer() {
    for v in file.vectors {
      XCTAssertEqual(v.ourSignedBytes(), v.signedData, v.name)
    }
  }

  func testServerSignatureVerifiesWithSecKeyOverOurSignedBytes() throws {
    let key = try secKey(publicKey.x963Representation, keyClass: kSecAttrKeyClassPublic)
    for v in file.vectors {
      XCTAssertTrue(
        SecKeyVerifySignature(
          key, .ecdsaSignatureMessageX962SHA256, v.ourSignedBytes() as CFData,
          v.signature as CFData, nil),
        v.name)
    }
  }

  func testHeaderMatchesServerForSameSignature() throws {
    for v in file.vectors {
      XCTAssertEqual(try v.sign { _ in v.signature }, v.authorization, v.name)
    }
  }

  func testHeaderFromSecKeySignerVerifiesOverServerSignedBytes() throws {
    let signer = secKeySigner(
      try secKey(privateKey.x963Representation, keyClass: kSecAttrKeyClassPrivate))
    for v in file.vectors {
      let header = try v.sign(signer)
      XCTAssertTrue(header.hasPrefix(v.headerPrefix), v.name)
      let der = base64URLDecoded(String(header.dropFirst(v.headerPrefix.count)))
      let signature = try P256.Signing.ECDSASignature(derRepresentation: der)
      XCTAssertTrue(publicKey.isValidSignature(signature, for: v.signedData), v.name)
    }
  }

  /// SecKey's X9.62 algorithms produce DER; RFC 4754 is the raw r||s form.
  func testSecKeyX962IsDERAndRFC4754IsRaw() throws {
    let key = try secKey(privateKey.x963Representation, keyClass: kSecAttrKeyClassPrivate)
    let message = Data("frict".utf8)

    let x962 = try secKeySigner(key)(message)
    XCTAssertEqual(x962.first, 0x30)
    XCTAssertEqual(Int(x962[x962.startIndex + 1]), x962.count - 2)
    XCTAssertTrue(
      publicKey.isValidSignature(try .init(derRepresentation: x962), for: message))

    var error: Unmanaged<CFError>?
    let raw = try XCTUnwrap(
      SecKeyCreateSignature(key, .ecdsaSignatureMessageRFC4754SHA256, message as CFData, &error)
        as Data?)
    XCTAssertEqual(raw.count, 64)
    XCTAssertTrue(
      publicKey.isValidSignature(try .init(rawRepresentation: raw), for: message))
  }

  private func secKey(_ x963: Data, keyClass: CFString) throws -> SecKey {
    var error: Unmanaged<CFError>?
    let attributes: [CFString: Any] = [
      kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeyClass: keyClass,
    ]
    guard let key = SecKeyCreateWithData(x963 as CFData, attributes as CFDictionary, &error)
    else {
      throw try XCTUnwrap(error).takeRetainedValue()
    }
    return key
  }
}

private func base64URLDecoded(_ s: String) -> Data {
  var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
  return Data(base64Encoded: b64)!
}
