import XCTest

@testable import Frict

/// Against a real frict-server: scripts/e2e.sh seeds the link's user, then checks the server no
/// longer holds it. Skipped without FRICT_E2E_PENDING_LINK.
@MainActor
final class PendingRemovalE2ETests: XCTestCase {
  let store = KeychainAccountStore(service: "app.frict.ios.e2e.pending")
  let pending = KeychainPendingRemovalStore(service: "app.frict.ios.e2e.pending")

  /// Removed anyway while the server is unreachable, the account keeps only its device_key and
  /// the server its enrollment; the next start tells the server, then deletes the key.
  func testRemoveAnywayThenRetryOnStart() async throws {
    #if DEBUG && targetEnvironment(simulator)
      guard let link = ProcessInfo.processInfo.environment["FRICT_E2E_PENDING_LINK"] else {
        throw XCTSkip("FRICT_E2E_PENDING_LINK is not set: run scripts/e2e.sh")
      }
      let vectors = try AppAttestVectors.load()
      let enrolling = AppModel(
        store: store, pending: pending, registrar: FakeRegistrar(),
        attester: TestAppAttester(ca: try vectors.testCA(), appID: vectors.appID))
      enrolling.link = link
      await enrolling.enroll()
      guard case .name(let account) = enrolling.screen else {
        return XCTFail("not enrolled: \(enrolling.message ?? "")")
      }

      let offline = FakeDeviceAPI()
      offline.response = .networkError("offline")
      let unreachable = AppModel(
        store: store, pending: pending, registrar: FakeRegistrar(), api: offline)
      await unreachable.remove(account)
      XCTAssertEqual(unreachable.serverNotTold?.account, account)
      unreachable.removeAnyway(account)

      XCTAssertEqual(try store.load(), [])
      XCTAssertEqual(
        try pending.load(),
        [PendingRemoval(host: account.host, userID: account.userID, deviceKey: account.keys.device)]
      )
      XCTAssertThrowsError(try storedSigner(account.keys.approval))
      let deviceSigner = try storedSigner(account.keys.device)
      let stillEnrolled = await Approvals(
        account: account, api: HTTPSDeviceAPI(), deviceSigner: { deviceSigner },
        unixSeconds: { Int64(Date().timeIntervalSince1970) }
      ).poll(shownID: nil)
      if case .failed(let reason) = stillEnrolled.update {
        XCTFail("the server should still hold the enrollment: \(reason)")
      }

      let started = AppModel(store: store, pending: pending, registrar: FakeRegistrar())
      started.foreground()
      defer { started.stopPolling() }
      let retried = await eventually { (try? self.pending.load())?.isEmpty == true }
      XCTAssertTrue(retried, "the start retried the removal")
      XCTAssertThrowsError(try storedSigner(account.keys.device))
    #else
      throw XCTSkip("the e2e runs a Debug simulator build")
    #endif
  }
}
