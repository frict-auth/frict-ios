import Darwin
import SwiftUI
import UIKit
import XCTest

@testable import Frict

/// What the screens show, read from their accessibility elements as VoiceOver would.
@MainActor
final class ScreenTests: XCTestCase {
  let accounts = [
    Account(
      host: "a.example.org", userID: "DUAAAAAAAAAAAAAAAAAAAAAAAAAA", unlockMode: .biometryOnly,
      keys: KeyTags(device: "dA", approval: "aA"), label: "alice @ a"),
    Account(
      host: "b.example.org:8443", userID: "DUBBBBBBBBBBBBBBBBBBBBBBBBBB",
      unlockMode: .biometryOrPasscode, keys: KeyTags(device: "dB", approval: "aB"),
      label: "bob @ b"),
    Account(
      host: "c.example.org", userID: "DUCCCCCCCCCCCCCCCCCCCCCCCCCC",
      unlockMode: .biometryOrPasscode, keys: KeyTags(device: "dC", approval: "aC"),
      label: "carol @ c"),
  ]

  func model(_ accounts: [Account]) -> AppModel {
    let ring = KeyRing(accounts)
    return AppModel(
      store: MemoryAccountStore(accounts), pending: MemoryPendingRemovalStore(),
      registrar: FakeRegistrar(), api: FakeDeviceAPI(), keys: FakeKeyMaker(),
      attester: FakeAttester(), unlocker: FakeUnlocker(ring), deviceSigner: ring.deviceSigner,
      holds: ring.holds)
  }

  func testAccountRowsShowLabelHostAndUnlockAndTheExplanationOnce() throws {
    let labels = try accessibilityLabels(ContentView(model: model(accounts)))

    XCTAssertEqual(
      labels.filter { $0.contains(accountsExplanation) }.count, 1, "\(labels)")
    for account in accounts {
      XCTAssertEqual(labels.filter { $0 == account.label }.count, 1, "\(account.label): \(labels)")
      XCTAssertTrue(labels.contains(account.host), "\(account.host): \(labels)")
      XCTAssertTrue(labels.contains("More for \(account.label)"), "\(labels)")
    }
    XCTAssertEqual(labels.filter { $0 == approvesWith(.biometryOnly) }.count, 1, "\(labels)")
    XCTAssertEqual(labels.filter { $0 == approvesWith(.biometryOrPasscode) }.count, 2, "\(labels)")
    XCTAssertTrue(labels.contains("No sign-in requests"), "\(labels)")
  }

  func testRequestCardNamesTheAccountUserIPAndApplication() throws {
    let model = model(accounts)
    model.apply(
      accounts[1],
      .show(
        Challenge(
          id: "X", username: "bob", ipaddr: "203.0.113.7",
          pushinfo: [
            PushInfoField(name: "Domain", value: "auth.example.org"),
            PushInfoField(name: "Application", value: "Wiki"),
          ], type: "authentik Login request", created: 1, expires: 2)))

    let labels = try accessibilityLabels(ContentView(model: model))

    for expected in [
      "Sign-in request", "For bob @ b", "User: bob", "From: 203.0.113.7",
      "Domain: auth.example.org", "Application: Wiki", "Approve", "Deny", "Not me",
    ] {
      XCTAssertEqual(labels.filter { $0 == expected }.count, 1, "\(expected): \(labels)")
    }
    XCTAssertFalse(labels.contains("No sign-in requests"), "\(labels)")
  }

  func testLostKeyRowSaysSo() throws {
    let model = model(accounts)
    model.apply(accounts[0], .keyLost(.approvalKey))

    let labels = try accessibilityLabels(ContentView(model: model))

    XCTAssertEqual(
      labels.filter { $0 == "This account can't approve sign-ins" }.count, 1, "\(labels)")
  }

  func testUpdateBannerOnlyWhileAServerAsksForIt() throws {
    let model = model(accounts)
    XCTAssertFalse(try accessibilityLabels(ContentView(model: model)).contains(updateRequiredText))

    model.apply(accounts[2], .updateRequired)

    let labels = try accessibilityLabels(ContentView(model: model))
    XCTAssertTrue(labels.contains("Update Frict"), "\(labels)")
    XCTAssertTrue(labels.contains(updateRequiredText), "\(labels)")
  }

  func testEveryScreenHasTheFooter() throws {
    let model = model(accounts)
    for screen in [AppModel.Screen.accounts, .enroll, .name(accounts[0])] {
      model.screen = screen
      let labels = try accessibilityLabels(ContentView(model: model))
      for expected in ["Privacy policy", "About", versionLine()] {
        XCTAssertTrue(labels.contains(expected), "\(screen) lacks \(expected): \(labels)")
      }
    }
  }

  func testAboutNamesCopyrightLicenseWarrantyAndIssues() throws {
    let labels = try accessibilityLabels(AboutView())

    XCTAssertTrue(labels.contains("Copyright (C) 2026 Geoffrey Freeman"), "\(labels)")
    XCTAssertTrue(
      labels.contains { $0.contains("GNU GPL v3.0") && $0.contains("without warranty") },
      "\(labels)")
    XCTAssertTrue(labels.contains("License text (GNU GPL v3.0)"), "\(labels)")
    XCTAssertTrue(labels.contains("GitHub issues"), "\(labels)")
  }

  /// Light or dark follows the system: the app never fixes one.
  func testAppearanceFollowsTheSystem() {
    XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "UIUserInterfaceStyle"))
  }
}

/// SwiftUI builds its accessibility elements only for an assistive client. This turns on the
/// simulator's accessibility runtime in this test process, as UI automation tools do.
@MainActor
private let accessibilityOn: Bool = {
  guard let lib = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
    let setEnabled = dlsym(lib, "_AXSSetAutomationEnabled")
  else { return false }
  unsafeBitCast(setEnabled, to: (@convention(c) (Int32) -> Void).self)(1)
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
  return true
}()

/// The accessibility labels `view` shows in a phone-sized window, in no particular order.
@MainActor
func accessibilityLabels(_ view: some View) throws -> [String] {
  XCTAssertTrue(accessibilityOn, "could not turn on the accessibility runtime")
  let scene = try XCTUnwrap(
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
  let window = UIWindow(windowScene: scene)
  window.frame = CGRect(x: 0, y: 0, width: 430, height: 2400)
  let host = UIHostingController(rootView: view)
  window.rootViewController = host
  window.makeKeyAndVisible()
  defer { window.isHidden = true }
  host.view.layoutIfNeeded()
  RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
  host.view.layoutIfNeeded()

  var labels: [String] = []
  var seen = Set<ObjectIdentifier>()
  func visit(_ element: Any) {
    guard let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted
    else { return }
    if object.isAccessibilityElement, let label = object.accessibilityLabel, !label.isEmpty {
      labels.append(label)
    }
    if let elements = object.accessibilityElements {
      elements.forEach(visit)
    } else {
      let count = object.accessibilityElementCount()
      if count != NSNotFound {
        for i in 0..<max(count, 0) {
          if let child = object.accessibilityElement(at: i) { visit(child) }
        }
      }
    }
    (object as? UIView)?.subviews.forEach(visit)
  }
  visit(host.view as Any)
  XCTAssertFalse(labels.isEmpty, "no accessibility elements")
  return labels
}
