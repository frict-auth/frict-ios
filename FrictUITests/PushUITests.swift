import XCTest

/// Pushes as a person gets them: scripts/e2e.sh pushes with `simctl push` what frict-server's
/// FCM sender makes, first for the app's account (FrictTests/PushE2ETests enrolls it), then
/// for a user on no account. Skipped without FRICT_E2E_FID.
final class PushUITests: XCTestCase {
  let label = "ios-e2e-push @ localhost"

  @MainActor
  func testTappedPushOpensOnlyItsAccountsRequest() throws {
    guard let fid = ProcessInfo.processInfo.environment["FRICT_E2E_FID"] else {
      throw XCTSkip("FRICT_E2E_FID is not set: run scripts/e2e.sh")
    }
    let app = XCUIApplication()
    app.launchEnvironment["FRICT_E2E_FID"] = fid
    app.launch()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = springboard.buttons["Allow"]
    XCTAssertTrue(allow.waitForExistence(timeout: 60), "asks to notify once it has an account")
    allow.tap()
    XCUIDevice.shared.press(.home)

    let shown = try tapNotification(springboard)
    for secret in [label, "localhost", "ios-e2e-push", "e2e-user", "203.0.113.7", "Wiki"] {
      XCTAssertFalse(shown.contains(secret), "the notification shows \(secret): \(shown)")
    }
    XCTAssertTrue(app.staticTexts["For \(label)"].waitForExistence(timeout: 30))
    XCTAssertTrue(app.staticTexts["User: e2e-user"].exists)
    XCTAssertTrue(app.staticTexts["Application: Wiki"].exists)
    app.buttons["Approve"].tap()
    XCTAssertTrue(app.staticTexts["Approved."].waitForExistence(timeout: 30))
    XCUIDevice.shared.press(.home)

    _ = try tapNotification(springboard)
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
    let anyCard = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'For '"))
    XCTAssertFalse(anyCard.firstMatch.waitForExistence(timeout: 10), "\(anyCard.firstMatch)")
    XCTAssertFalse(app.staticTexts["This account was removed."].exists)
    XCTAssertTrue(app.staticTexts["No sign-in requests"].exists)
  }

  /// Taps the next "Sign-in request" notification and returns what it showed.
  @MainActor
  private func tapNotification(_ springboard: XCUIApplication) throws -> String {
    let notification = springboard.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS 'Sign-in request'")).firstMatch
    guard notification.waitForExistence(timeout: 180) else { throw NoNotification() }
    let shown = notification.label
    notification.tap()
    return shown
  }
}

struct NoNotification: Error {}
