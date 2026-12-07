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

  /// The app's own enrollment, with App Attest emulated under the test CA of
  /// app-attest-vectors.json. frict-server trusts only Apple's root, so it parses the body,
  /// verifies the device_key signature, then refuses the attestation (untrusted_chain in its
  /// log), and the app keeps nothing. scripts/e2e.sh then verifies the request's app_attest
  /// with frict-server's verifier under the test root.
  func testAppEnrollmentReachesAppAttest() async throws {
    #if DEBUG && targetEnvironment(simulator)
      let activation = try link()
      let vectors = try AppAttestVectors.load()
      let store = KeychainAccountStore(service: "app.frict.ios.e2e.\(UUID().uuidString)")
      let tags = KeyTags.random()
      let enroller = Enroller(
        keys: platformKeyMaker(),
        attester: TestAppAttester(ca: try vectors.testCA(), appID: vectors.appID), store: store,
        api: HTTPSDeviceAPI(), newTags: { tags })

      let result = await enroller.enroll(
        "frict://enroll?code=\(activation.code)&host=\(activation.host)&user_id=\(activation.userID)",
        mode: .biometryOrPasscode)

      XCTAssertEqual(result, .rejected(status: 401))
      XCTAssertEqual(try store.load(), [])
      XCTAssertThrowsError(try storedSigner(tags.device), "refused enrollment keeps no keys")
    #else
      throw XCTSkip("the e2e runs a Debug simulator build")
    #endif
  }
}
