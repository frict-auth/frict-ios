import CryptoKit
import XCTest

@testable import Frict

/// Vectors made by frict-server's own code: see scripts/gen-vectors.sh.
struct AppAttestVectors: Decodable {
  struct CA: Decodable {
    let intermediate: Data
    let intermediateSubject: Data
    let intermediateKeyPKCS8: Data

    enum CodingKeys: String, CodingKey {
      case intermediate
      case intermediateSubject = "intermediate_subject"
      case intermediateKeyPKCS8 = "intermediate_key_pkcs8"
    }
  }

  let appID: String
  let ca: CA
  let userID: String
  let activationCode: String
  let deviceKey: String
  let approvalKey: String
  let keyIDBase64: String
  let keyID: String
  let clientData: Data
  let attestClientDataHash: Data
  let assertClientDataHash: Data

  enum CodingKeys: String, CodingKey {
    case ca
    case appID = "app_id"
    case userID = "user_id"
    case activationCode = "activation_code"
    case deviceKey = "device_key"
    case approvalKey = "approval_key"
    case keyIDBase64 = "key_id_base64"
    case keyID = "key_id"
    case clientData = "client_data"
    case attestClientDataHash = "attest_client_data_hash"
    case assertClientDataHash = "assert_client_data_hash"
  }

  static func load() throws -> AppAttestVectors {
    let url = try XCTUnwrap(
      Bundle(for: AppAttestTests.self).url(
        forResource: "app-attest-vectors", withExtension: "json"))
    return try JSONDecoder().decode(AppAttestVectors.self, from: Data(contentsOf: url))
  }

  /// The test CA whose root scripts/e2e.sh verifies the simulator's attestation under.
  #if DEBUG && targetEnvironment(simulator)
    func testCA() throws -> TestCA {
      TestCA(
        certificate: ca.intermediate, subject: ca.intermediateSubject,
        key: try P256.Signing.PrivateKey(derRepresentation: ca.intermediateKeyPKCS8))
    }
  #endif
}

@MainActor
final class AppAttestTests: XCTestCase {
  func testClientDataMatchesServer() throws {
    let v = try AppAttestVectors.load()
    XCTAssertEqual(
      appAttestClientData(
        userID: v.userID, code: v.activationCode, deviceKey: v.deviceKey,
        approvalKey: v.approvalKey),
      v.clientData)
  }

  func testEnrollmentAsksAppAttestForTheServersHashes() async throws {
    let v = try AppAttestVectors.load()
    let attester = FakeAttester(keyID: v.keyIDBase64)
    let keys = EnrollmentKeys(
      deviceKey: base64URLDecoded(v.deviceKey), approvalKey: base64URLDecoded(v.approvalKey),
      deviceSigner: { _ in Data() })

    let proof = try await attestEnrollment(
      attester, userID: v.userID, code: v.activationCode, keys: keys)

    XCTAssertEqual(attester.attested.map(\.keyID), [v.keyIDBase64])
    XCTAssertEqual(
      attester.attested.map(\.clientDataHash), [v.attestClientDataHash],
      "attestKey's clientDataHash must be the server's SHA-256 of the activation code")
    XCTAssertEqual(attester.asserted.map(\.keyID), [v.keyIDBase64])
    XCTAssertEqual(
      attester.asserted.map(\.clientDataHash), [v.assertClientDataHash],
      "generateAssertion's clientDataHash must be the server's SHA-256 of its client data")
    XCTAssertEqual(proof.keyID, v.keyID, "key_id is generateKey's bytes as base64url")
  }

  func testKeyIDThatIsNotBase64IsRefused() async {
    let attester = FakeAttester(keyID: "not base64!")
    let keys = EnrollmentKeys(deviceKey: Data(), approvalKey: Data(), deviceSigner: { _ in Data() })
    do {
      _ = try await attestEnrollment(attester, userID: userID, code: "C", keys: keys)
      XCTFail("a key ID that is not base64 must be refused")
    } catch {
      XCTAssertEqual(error as? AppAttestError, .badKeyID("not base64!"))
    }
    XCTAssertTrue(attester.attested.isEmpty)
  }
}
