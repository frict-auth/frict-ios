import XCTest

@testable import Frict

/// Against a real frict-server. scripts/e2e.sh issues the link, enrolls it through frict-server's
/// own enroll handler trusting the test App Attest root, and sends three logins as Authentik
/// does. It runs testApproveDenyNotMe, waits for Authentik's three results, then runs
/// testRemove: frict-server deletes an answered challenge whose /auth has not closed it yet if
/// the device is removed first. Both share the account through `store`. Skipped without
/// FRICT_E2E_SEEDED_LINK.
@MainActor
final class ApproveE2ETests: XCTestCase {
  let store = KeychainAccountStore(service: "app.frict.ios.e2e.approve")
  let pending = KeychainPendingRemovalStore(service: "app.frict.ios.e2e.approve")

  func seededLink() throws -> String {
    guard let link = ProcessInfo.processInfo.environment["FRICT_E2E_SEEDED_LINK"] else {
      throw XCTSkip("FRICT_E2E_SEEDED_LINK is not set: run scripts/e2e.sh")
    }
    return link
  }

  func testApproveDenyNotMe() async throws {
    #if DEBUG && targetEnvironment(simulator)
      let link = try seededLink()
      let vectors = try AppAttestVectors.load()
      let model = AppModel(
        store: store, pending: pending, registrar: FakeRegistrar(),
        attester: TestAppAttester(ca: try vectors.testCA(), appID: vectors.appID))
      model.open(try XCTUnwrap(URL(string: link)))
      await model.enroll()
      guard case .name(let enrolled) = model.screen else {
        return XCTFail("not enrolled: \(model.message ?? "")")
      }
      model.saveName(enrolled)
      XCTAssertTrue(model.returnHint, "opened from a link")
      defer { model.stopPolling() }
      let account = try XCTUnwrap(model.accounts.first)
      XCTAssertEqual(account.label, "ios-e2e-approve @ localhost")

      var answered: [String] = []
      for answer in Answer.allCases {
        let challenge = try await nextChallenge(model, account, after: answered)
        XCTAssertEqual(challenge.username, "e2e-user")
        XCTAssertEqual(challenge.ipaddr, "203.0.113.7")
        XCTAssertEqual(
          challenge.pushinfo,
          [
            PushInfoField(name: "Domain", value: "auth.example.org"),
            PushInfoField(name: "Application", value: "Wiki"),
          ])

        await model.answer(account, answer)

        XCTAssertEqual(model.state(account).status, Frict.answered(answer))
        answered.append(challenge.id)
      }

      let replay = await Approvals(
        account: account, api: HTTPSDeviceAPI(),
        deviceSigner: { try keychainDeviceSigner(account.keys) },
        unixSeconds: { Int64(Date().timeIntervalSince1970) }
      ).answer(answered[0], .approve, approvalSigner: try storedSigner(account.keys.approval))
      XCTAssertEqual(replay, .notPending, "an answered challenge stays answered")
    #else
      throw XCTSkip("the e2e runs a Debug simulator build")
    #endif
  }

  func testRemove() async throws {
    #if DEBUG && targetEnvironment(simulator)
      _ = try seededLink()
      let model = AppModel(store: store, pending: pending, registrar: FakeRegistrar())
      let account = try XCTUnwrap(model.accounts.first, "run testApproveDenyNotMe first")

      await model.remove(account)

      XCTAssertEqual(model.message, "Removed \(account.label).")
      XCTAssertEqual(try store.load(), [])
      XCTAssertThrowsError(try storedSigner(account.keys.device))
      XCTAssertThrowsError(try storedSigner(account.keys.approval))
    #else
      throw XCTSkip("the e2e runs a Debug simulator build")
    #endif
  }

  /// The first challenge shown for `account` that is not one of `seen`.
  private func nextChallenge(_ model: AppModel, _ account: Account, after seen: [String])
    async throws -> Challenge
  {
    for _ in 0..<1200 {
      if let challenge = model.state(account).challenge, !seen.contains(challenge.id) {
        return challenge
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw NoChallenge(seen: seen)
  }
}

struct NoChallenge: Error {
  let seen: [String]
}
