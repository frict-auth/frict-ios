import CryptoKit
import XCTest

@testable import Frict

/// The FID request against frict-server's own vector (scripts/gen-vectors.sh).
final class FIDSigningTests: XCTestCase {
  @MainActor
  func testFIDRequestIsTheServersBytesSignedWithTheDeviceKey() async throws {
    let url = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "signing-vectors", withExtension: "json"))
    let file = try JSONDecoder().decode(
      DeviceSigningTests.VectorFile.self, from: Data(contentsOf: url))
    let v = try XCTUnwrap(file.vectors.first { $0.name == "fid, multibyte UTF-8" })
    let key = try P256.Signing.PrivateKey(
      derRepresentation: XCTUnwrap(Data(base64Encoded: file.privateKeyPKCS8)))
    let fid = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: v.bodyData) as? [String: String])["fid"]
    let api = FakeDeviceAPI()
    api.response = json("{}")
    let approvals = Approvals(
      host: "frict.test", userID: v.userID, api: api,
      deviceSigner: { { try key.signature(for: $0).derRepresentation } },
      unixSeconds: { v.unixSeconds })

    let result = await approvals.sendFID(try XCTUnwrap(fid))

    XCTAssertEqual(result, .sent)
    let sent = try XCTUnwrap(api.sent.first)
    XCTAssertEqual(sent.path, v.path)
    XCTAssertEqual(sent.body, v.bodyData)
    XCTAssertEqual(
      signedBytes(userID: v.userID, unixSeconds: v.unixSeconds, path: sent.path, body: sent.body),
      v.signedData)
    XCTAssertTrue(verifies(sent, with: key.publicKey, userID: v.userID, unixSeconds: v.unixSeconds))
  }
}

@MainActor
final class PushTests: XCTestCase {
  let alice = account(1, host: "a.example.org")
  let bob = account(2, host: "b.example.org")
  let challengeJSON = """
    {"challenge_id":"CCCCCCCCCCCCCCCCCCCCCC","username":"bob","ipaddr":"203.0.113.7",\
    "pushinfo":"Application=Wiki","type":"authentik Login request","created":1,"expires":2}
    """

  lazy var ring = KeyRing([alice, bob])
  lazy var api = FakeDeviceAPI()
  lazy var store = MemoryAccountStore([alice, bob])
  lazy var pending = MemoryPendingRemovalStore()
  lazy var registrar = FakeRegistrar()

  func model() -> AppModel {
    let ring = ring
    return AppModel(
      store: store, pending: pending, registrar: registrar, api: api, keys: FakeKeyMaker(),
      attester: FakeAttester(), unlocker: FakeUnlocker(ring), deviceSigner: ring.deviceSigner,
      holds: ring.holds, deleteKey: { ring.keys[$0] = nil }, unixSeconds: { testNow })
  }

  /// A server with one pending challenge for anyone who asks.
  func serveChallenge() {
    api.respond = { [challengeJSON] request in
      switch request.path {
      case pendingPath: json(#"{"challenge_ids":["CCCCCCCCCCCCCCCCCCCCCC"],"poll_interval":5}"#)
      case challengePath: json(challengeJSON)
      default: json("{}")
      }
    }
  }

  // MARK: FID

  func testRegistersOncePerLaunchAndOnlyWithAnAccount() {
    let empty = AppModel(
      store: MemoryAccountStore(), pending: pending, registrar: registrar, api: api)
    empty.foreground()
    XCTAssertEqual(registrar.registrations, 0)

    let model = model()
    model.foreground()
    model.foreground()
    model.stopPolling()
    XCTAssertEqual(registrar.registrations, 1)
  }

  func testFIDGoesToEachAccountsServerSignedWithItsDeviceKey() async throws {
    api.response = json("{}")
    let model = model()

    await model.registered("fid-1")

    let sent = api.sent(to: fidPath)
    XCTAssertEqual(Set(sent.map(\.host)), [alice.host, bob.host])
    for account in [alice, bob] {
      let request = try XCTUnwrap(sent.first { $0.host == account.host })
      XCTAssertEqual(String(decoding: request.body, as: UTF8.self), #"{"fid":"fid-1"}"#)
      XCTAssertTrue(
        verifies(
          request, with: ring.publicKey(account.keys.device), userID: account.userID,
          unixSeconds: testNow), "signed with \(account.label)'s device_key")
      XCTAssertFalse(
        verifies(
          request, with: ring.publicKey(account.keys.approval), userID: account.userID,
          unixSeconds: testNow), "never with the approval_key")
    }
  }

  func testAnAccountEnrolledLaterGetsTheFID() async throws {
    let ring = ring
    let keys = FakeKeyMaker()
    let newDeviceKey = keys.device
    let model = AppModel(
      store: MemoryAccountStore([alice]), pending: pending, registrar: registrar, api: api,
      keys: keys, attester: FakeAttester(), unlocker: FakeUnlocker(ring),
      deviceSigner: { tags in
        if ring.holds(tags.device) { return try ring.deviceSigner(tags) }
        return { try newDeviceKey.signature(for: $0).derRepresentation }
      }, holds: ring.holds, unixSeconds: { testNow })
    api.response = json("{}")
    await model.registered("fid-1")
    api.sent = []
    api.response = json(#"{"username":"carol"}"#)

    model.link = activationLink(host: "c.example.org")
    await model.enroll()

    XCTAssertEqual(api.sent.map(\.path), [enrollPath, fidPath])
    let sent = try XCTUnwrap(api.sent.last)
    XCTAssertEqual(sent.host, "c.example.org")
    XCTAssertTrue(
      verifies(sent, with: newDeviceKey.publicKey, userID: userID, unixSeconds: testNow))
  }

  func testRemovingTheLastAccountUnregistersEvenWithARemovalPending() async {
    store = MemoryAccountStore([alice])
    api.response = .networkError("offline")
    let model = model()

    await model.remove(alice)
    model.removeAnyway(alice)

    XCTAssertEqual(pending.removals.count, 1)
    XCTAssertEqual(registrar.unregistrations, 1)
    XCTAssertNil(model.fid)
  }

  // MARK: Tapping a push

  func testTapShowsThatAccountsRequestAsItsServerReturnsIt() async throws {
    serveChallenge()
    let model = model()
    model.screen = .enroll

    await model.openPush(userID: bob.userID)

    XCTAssertEqual(model.screen, .accounts)
    XCTAssertEqual(api.sent.map(\.path), [pendingPath, challengePath])
    XCTAssertEqual(Set(api.sent.map(\.host)), [bob.host])
    XCTAssertEqual(
      model.state(bob).challenge,
      Challenge(
        id: "CCCCCCCCCCCCCCCCCCCCCC", username: "bob", ipaddr: "203.0.113.7",
        pushinfo: [PushInfoField(name: "Application", value: "Wiki")],
        type: "authentik Login request", created: 1, expires: 2))
    XCTAssertNil(model.state(alice).challenge)
  }

  func testTapForNoSingleAccountSendsNothingAndShowsNothing() async {
    serveChallenge()
    let twin = Account(
      host: "c.example.org", userID: alice.userID, unlockMode: .biometryOrPasscode,
      keys: KeyTags(device: "dT", approval: "aT"), label: "twin")
    store = MemoryAccountStore([alice, bob, twin])
    pending = MemoryPendingRemovalStore([
      PendingRemoval(host: "d.example.org", userID: "DU-gone", deviceKey: "dG")
    ])
    let model = model()

    for userID in [nil, "DUUNKNOWNUNKNOWNUNKNOWNUNKN", alice.userID] {
      await model.openPush(userID: userID)
    }

    XCTAssertEqual(api.sent.map(\.path), [], "no server hears of it")
    XCTAssertNil(model.message)
    XCTAssertTrue(model.states.values.allSatisfy { $0.challenge == nil })
  }

  func testTapForAPendingRemovalSaysRemovedAndRetriesWithItsDeviceKey() async throws {
    let gone = PendingRemoval(host: "d.example.org", userID: "DU-gone", deviceKey: "dG")
    ring.keys["dG"] = P256.Signing.PrivateKey()
    let goneKey = ring.publicKey("dG")
    pending = MemoryPendingRemovalStore([gone])
    api.response = json("{}")
    let model = model()

    await model.openPush(userID: gone.userID)

    XCTAssertEqual(model.message, removedMessage)
    let sent = try XCTUnwrap(api.sent.first)
    XCTAssertEqual(api.sent.count, 1)
    XCTAssertEqual(sent.host, gone.host)
    XCTAssertEqual(sent.path, removePath)
    XCTAssertTrue(verifies(sent, with: goneKey, userID: gone.userID, unixSeconds: testNow))
    XCTAssertEqual(pending.removals, [])
    XCTAssertFalse(ring.holds("dG"))
  }

  func testPushUserIDIsTheOnlyFieldRead() {
    XCTAssertEqual(
      pushUserID([
        "aps": ["alert": ["title": "Sign-in request"]], "user_id": "DUX",
        "challenge_id": "CCCCCCCCCCCCCCCCCCCCCC",
      ]), "DUX")
    XCTAssertNil(pushUserID(["user_id": 7]))
  }
}

/// Remove anyway keeps the device_key and a pending removal until the server confirms.
@MainActor
final class PendingRemovalTests: XCTestCase {
  let alice = account(1, host: "a.example.org")
  let bob = account(2, host: "b.example.org")

  lazy var ring = KeyRing([alice, bob])
  lazy var api = FakeDeviceAPI()
  lazy var store = MemoryAccountStore([alice, bob])
  lazy var pending = MemoryPendingRemovalStore()

  func model() -> AppModel {
    let ring = ring
    return AppModel(
      store: store, pending: pending, registrar: FakeRegistrar(), api: api,
      keys: FakeKeyMaker(), attester: FakeAttester(), unlocker: FakeUnlocker(ring),
      deviceSigner: ring.deviceSigner, holds: ring.holds, deleteKey: { ring.keys[$0] = nil },
      unixSeconds: { testNow })
  }

  var aliceRemoval: PendingRemoval {
    PendingRemoval(host: alice.host, userID: alice.userID, deviceKey: alice.keys.device)
  }

  func removedAnyway() async -> AppModel {
    api.response = .networkError("offline")
    let model = model()
    await model.remove(alice)
    model.removeAnyway(alice)
    api.sent = []
    return model
  }

  func testRemoveAnywayKeepsOnlyTheDeviceKeyAndHostAndUserID() async {
    let model = await removedAnyway()

    XCTAssertEqual(model.accounts, [bob])
    XCTAssertEqual(store.accounts, [bob])
    XCTAssertEqual(pending.removals, [aliceRemoval])
    XCTAssertTrue(ring.holds(alice.keys.device))
    XCTAssertFalse(ring.holds(alice.keys.approval))
  }

  func testRemoveAnywayTwiceKeepsOnePendingRemoval() async {
    let model = await removedAnyway()

    model.removeAnyway(alice)

    XCTAssertEqual(pending.removals, [aliceRemoval])
  }

  func testFailedRetryKeepsTheDeviceKey() async {
    for response in [
      DeviceResponse.networkError("offline"), json(#"{"error":"internal"}"#, status: 500),
      .updateRequired, json(#"{"error":"unauthorized"}"#, status: 401),
    ] {
      ring = KeyRing([alice, bob])
      pending = MemoryPendingRemovalStore()
      let model = await removedAnyway()
      api.response = response

      await model.retryPendingRemovals()

      XCTAssertEqual(api.sent.map(\.path), [removePath], "\(response)")
      XCTAssertEqual(pending.removals, [aliceRemoval], "\(response)")
      XCTAssertTrue(ring.holds(alice.keys.device), "\(response)")
    }
  }

  func testConfirmedRetryDeletesTheRecordThenTheDeviceKey() async throws {
    for status in [200, 404] {
      ring = KeyRing([alice, bob])
      pending = MemoryPendingRemovalStore()
      let model = await removedAnyway()
      let deviceKey = ring.publicKey(alice.keys.device)
      api.response = json("{}", status: status)

      await model.retryPendingRemovals()

      let sent = try XCTUnwrap(api.sent.first)
      XCTAssertEqual(sent.host, alice.host)
      XCTAssertTrue(verifies(sent, with: deviceKey, userID: alice.userID, unixSeconds: testNow))
      XCTAssertEqual(pending.removals, [], "HTTP \(status)")
      XCTAssertFalse(ring.holds(alice.keys.device), "HTTP \(status)")
      XCTAssertTrue(ring.holds(bob.keys.device))
    }
  }

  func testForegroundRetries() async {
    let model = await removedAnyway()
    api.response = json("{}")

    model.foreground()
    defer { model.stopPolling() }

    let retried = await eventually { self.pending.removals.isEmpty }
    XCTAssertTrue(retried, "sent: \(api.sent.map(\.path))")
    XCTAssertTrue(api.sent.contains { $0.path == removePath && $0.host == alice.host })
  }

  func testUndroppableRecordKeepsTheDeviceKey() async {
    let model = await removedAnyway()
    api.response = json("{}")
    pending.failSaves = true

    await model.retryPendingRemovals()

    XCTAssertEqual(pending.removals, [aliceRemoval])
    XCTAssertTrue(ring.holds(alice.keys.device))
  }

  func testLostDeviceKeyDropsTheRecordWithoutARequest() async {
    let model = await removedAnyway()
    ring.keys[alice.keys.device] = nil

    await model.retryPendingRemovals()

    XCTAssertEqual(api.sent.count, 0)
    XCTAssertEqual(pending.removals, [])
  }

  func testUnsavedRemovalChangesNothing() async {
    api.response = .networkError("offline")
    pending.failSaves = true
    let model = model()
    await model.remove(alice)

    model.removeAnyway(alice)

    XCTAssertEqual(store.accounts, [alice, bob])
    XCTAssertTrue(ring.holds(alice.keys.approval))
    XCTAssertEqual(model.state(alice).status, "Could not remove the account from this phone.")
  }

  func testPendingRemovalsDoNotCountTowardTheCap() async {
    let nine = (1...9).map { account($0, host: "h\($0).example.org") }
    store = MemoryAccountStore(nine)
    pending = MemoryPendingRemovalStore(
      (1...3).map { PendingRemoval(host: "p.example.org", userID: "DU\($0)", deviceKey: "p\($0)") })
    api.response = json(#"{"username":"ten"}"#)
    let model = model()

    model.link = activationLink(host: "ten.example.org")
    await model.enroll()

    XCTAssertEqual(store.accounts.count, 10, model.message ?? "")
  }
}
