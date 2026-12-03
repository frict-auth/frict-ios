import XCTest

@testable import Frict

/// Enrolls against a real frict-server: scripts/e2e.sh issues the activation link through
/// the Duo API, runs these tests with it, then checks the server's log for what each request
/// reached. Skipped without FRICT_E2E_LINK.
@MainActor
final class EnrollE2ETests: XCTestCase {
  func link() throws -> Activation {
    guard let link = ProcessInfo.processInfo.environment["FRICT_E2E_LINK"] else {
      throw XCTSkip("FRICT_E2E_LINK is not set: run scripts/e2e.sh")
    }
    return try XCTUnwrap(parseActivation(link), link)
  }

  /// The app's own enrollment. frict-server requires an Android attestation chain, which an
  /// iPhone can't make, so it refuses the request (bad_enroll_body in its log) and the app
  /// keeps nothing.
  func testAppEnrollmentIsRefusedForLackOfAttestation() async throws {
    let activation = try link()
    let store = KeychainAccountStore(service: "app.frict.ios.e2e.\(UUID().uuidString)")
    let tags = KeyTags.random()
    let enroller = Enroller(
      keys: platformKeyMaker(), store: store, api: HTTPSDeviceAPI(), newTags: { tags })

    let result = await enroller.enroll(
      "frict://enroll?code=\(activation.code)&host=\(activation.host)&user_id=\(activation.userID)",
      mode: .biometryOrPasscode)

    XCTAssertEqual(result, .rejected(status: 401))
    XCTAssertEqual(try store.load(), [])
    XCTAssertThrowsError(try storedSigner(tags.device), "refused enrollment keeps no keys")
  }

  /// The same keys and signature with a placeholder attestation added: frict-server checks the
  /// device_key signature before the attestation, so attestation_rejected in its log proves
  /// it accepted the app's signature at the enroll endpoint.
  func testServerAcceptsTheAppSignatureAndRejectsOnlyTheAttestation() async throws {
    let activation = try link()
    let maker = platformKeyMaker()
    let tags = KeyTags.random()
    defer { maker.delete(tags) }
    let keys = try maker.create(tags, mode: .biometryOrPasscode)

    var fields = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: enrollBody(code: activation.code, keys: keys, fid: noFID)) as? [String: Any])
    fields["attestation"] = ["device_key": ["AA"], "approval_key": ["AA"]]
    let body = try JSONSerialization.data(withJSONObject: fields)
    let auth = try authorization(
      signer: keys.deviceSigner, userID: activation.userID,
      unixSeconds: Int64(Date().timeIntervalSince1970), path: enrollPath, body: body)

    let response = await HTTPSDeviceAPI().post(
      host: activation.host, path: enrollPath, body: body, authorization: auth)

    XCTAssertEqual(
      response, .ok(status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8) + [0x0a]))
  }
}
