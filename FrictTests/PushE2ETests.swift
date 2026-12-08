import XCTest

@testable import Frict

/// Enrolls FRICT_E2E_PUSH_LINK's user as the app's own account, for FrictUITests/PushUITests
/// to receive pushes for. Skipped without FRICT_E2E_PUSH_LINK.
@MainActor
final class PushE2ETests: XCTestCase {
  func testEnrollTheAppsAccount() async throws {
    #if DEBUG && targetEnvironment(simulator)
      guard let link = ProcessInfo.processInfo.environment["FRICT_E2E_PUSH_LINK"] else {
        throw XCTSkip("FRICT_E2E_PUSH_LINK is not set: run scripts/e2e.sh")
      }
      let vectors = try AppAttestVectors.load()
      let model = AppModel(
        registrar: FakeRegistrar(),
        attester: TestAppAttester(ca: try vectors.testCA(), appID: vectors.appID))
      model.link = link
      await model.enroll()
      guard case .name(let account) = model.screen else {
        return XCTFail("not enrolled: \(model.message ?? "")")
      }
      model.saveName(account)
      model.stopPolling()
      XCTAssertEqual(try KeychainAccountStore().load().map(\.label), ["ios-e2e-push @ localhost"])
    #else
      throw XCTSkip("the e2e runs a Debug simulator build")
    #endif
  }
}
