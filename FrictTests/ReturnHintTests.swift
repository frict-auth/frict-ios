import XCTest

@testable import Frict

/// iOS gives no way back to the browser that opened the activation link, so an account
/// enrolled from such a link says how to get there.
@MainActor
final class ReturnHintTests: XCTestCase {
  lazy var api = FakeDeviceAPI()

  struct NotEnrolled: Error {
    let message: String
  }

  func model() -> AppModel {
    let keys = FakeKeyMaker()
    let device = keys.device
    return AppModel(
      store: MemoryAccountStore(), pending: MemoryPendingRemovalStore(),
      registrar: FakeRegistrar(), api: api, keys: keys, attester: FakeAttester(),
      deviceSigner: { _ in { try device.signature(for: $0).derRepresentation } },
      holds: { _ in true })
  }

  func enrolled(_ model: AppModel) async throws -> Account {
    await model.enroll()
    guard case .name(let account) = model.screen else {
      throw NotEnrolled(message: model.message ?? "")
    }
    return account
  }

  func testOpenedLinkShowsTheHintWhileNamingAndAfter() async throws {
    let model = model()
    model.open(try XCTUnwrap(URL(string: activationLink())))

    let account = try await enrolled(model)

    XCTAssertTrue(model.returnHint)
    XCTAssertTrue(try accessibilityLabels(ContentView(model: model)).contains(returnHintText))
    model.saveName(account)
    model.stopPolling()
    XCTAssertEqual(model.screen, .accounts)
    XCTAssertTrue(model.returnHint)
    XCTAssertTrue(try accessibilityLabels(ContentView(model: model)).contains(returnHintText))

    model.background()
    XCTAssertFalse(model.returnHint)
    XCTAssertFalse(try accessibilityLabels(ContentView(model: model)).contains(returnHintText))
  }

  func testPastedLinkShowsNoHint() async throws {
    let model = model()
    model.link = activationLink()

    let account = try await enrolled(model)

    XCTAssertFalse(model.returnHint)
    XCTAssertFalse(try accessibilityLabels(ContentView(model: model)).contains(returnHintText))
    model.saveName(account)
    model.stopPolling()
    XCTAssertFalse(model.returnHint)
  }

  func testScannedCodeShowsNoHint() async throws {
    let model = model()
    XCTAssertTrue(model.scanned(activationLink()))

    _ = try await enrolled(model)

    XCTAssertFalse(model.returnHint)
  }

  func testLinkPastedOverAnOpenedOneShowsNoHint() async throws {
    let model = model()
    model.open(try XCTUnwrap(URL(string: activationLink(code: "OPENED"))))
    model.link = activationLink(code: "PASTED")

    _ = try await enrolled(model)

    XCTAssertFalse(model.returnHint)
  }

  func testRefusedEnrollmentShowsNoHint() async throws {
    api.response = json("{}", status: 401)
    let model = model()
    model.open(try XCTUnwrap(URL(string: activationLink())))

    await model.enroll()

    XCTAssertEqual(model.screen, .enroll)
    XCTAssertFalse(model.returnHint)
  }
}
