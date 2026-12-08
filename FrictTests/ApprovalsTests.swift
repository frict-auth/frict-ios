import CryptoKit
import XCTest

@testable import Frict

/// Answer and removal bodies against vectors made by frict-server's own code
/// (scripts/gen-vectors.sh).
final class AnswerSigningTests: XCTestCase {
  var file: DeviceSigningTests.VectorFile!
  var key: P256.Signing.PrivateKey!

  override func setUpWithError() throws {
    let url = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "signing-vectors", withExtension: "json"))
    file = try JSONDecoder().decode(
      DeviceSigningTests.VectorFile.self, from: Data(contentsOf: url))
    key = try P256.Signing.PrivateKey(
      derRepresentation: XCTUnwrap(Data(base64Encoded: file.privateKeyPKCS8)))
  }

  func vector(_ name: String) throws -> DeviceSigningTests.Vector {
    try XCTUnwrap(file.vectors.first { $0.name == name }, name)
  }

  func testEachAnswerBodyIsTheServersBytes() throws {
    let names: [Answer: String] = [
      .approve: "answer approve", .deny: "answer deny", .notMe: "answer not me",
    ]
    for answer in Answer.allCases {
      let v = try vector(names[answer]!)
      XCTAssertEqual(
        String(
          decoding: try requestBody(answerFields("BBBBBBBBBBBBBBBBBBBBBB", answer)), as: UTF8.self),
        v.body, v.name)
    }
  }

  func testNotMeIsADenyWithReasonNotMe() throws {
    XCTAssertEqual(
      answerFields("id", .notMe), ["challenge_id": "id", "decision": "deny", "reason": "not_me"])
    XCTAssertEqual(
      answerFields("id", .deny), ["challenge_id": "id", "decision": "deny", "reason": "cancel"])
    XCTAssertEqual(answerFields("id", .approve), ["challenge_id": "id", "decision": "approve"])
  }

  /// The signed bytes cover the path, so the challenge ID and answer, exactly as the server
  /// rebuilds them.
  @MainActor
  func testAnswerRequestIsSignedOverTheServersSignedBytes() async throws {
    let names: [Answer: String] = [
      .approve: "answer approve", .deny: "answer deny", .notMe: "answer not me",
    ]
    for answer in Answer.allCases {
      let v = try vector(names[answer]!)
      let api = FakeDeviceAPI()
      api.response = json("{}")
      let approvals = Approvals(
        account: Account(
          host: "frict.test", userID: v.userID, unlockMode: .biometryOrPasscode,
          keys: KeyTags(device: "d", approval: "a"), label: "x"),
        api: api,
        deviceSigner: {
          XCTFail("an answer never uses the device_key")
          return { $0 }
        },
        unixSeconds: { v.unixSeconds })
      let key = key!
      let result = await approvals.answer(
        "BBBBBBBBBBBBBBBBBBBBBB", answer,
        approvalSigner: { try key.signature(for: $0).derRepresentation })

      XCTAssertEqual(result, .answered(answer))
      let sent = try XCTUnwrap(api.sent.first)
      XCTAssertEqual(sent.path, v.path)
      XCTAssertEqual(sent.body, v.bodyData)
      XCTAssertTrue(
        verifies(sent, with: key.publicKey, userID: v.userID, unixSeconds: v.unixSeconds), v.name)
      XCTAssertEqual(
        signedBytes(userID: v.userID, unixSeconds: v.unixSeconds, path: sent.path, body: sent.body),
        v.signedData, v.name)
    }
  }

  func testRemoveBodyIsTheServersBytes() throws {
    XCTAssertEqual(try requestBody([:]), try vector("remove").bodyData)
  }
}

let testNow: Int64 = 1_762_345_678

/// Accounts on two servers, each with its own keys.
@MainActor
final class AppModelApprovalTests: XCTestCase {
  let alice = Account(
    host: "a.example.org", userID: "DUAAAAAAAAAAAAAAAAAAAAAAAAAA", unlockMode: .biometryOnly,
    keys: KeyTags(device: "dA", approval: "aA"), label: "alice @ a")
  let bob = Account(
    host: "b.example.org", userID: "DUBBBBBBBBBBBBBBBBBBBBBBBBBB", unlockMode: .biometryOrPasscode,
    keys: KeyTags(device: "dB", approval: "aB"), label: "bob @ b")
  let challenge = Challenge(
    id: "CCCCCCCCCCCCCCCCCCCCCC", username: "bob", ipaddr: "203.0.113.7",
    pushinfo: [PushInfoField(name: "Application", value: "Wiki")], type: "authentik Login request",
    created: testNow, expires: testNow + 60)

  lazy var ring = KeyRing([alice, bob])
  lazy var api = FakeDeviceAPI()
  lazy var unlocker = FakeUnlocker(ring)
  lazy var store = MemoryAccountStore([alice, bob])
  lazy var keys = FakeKeyMaker()

  func model() -> AppModel {
    AppModel(
      store: store, pending: MemoryPendingRemovalStore(), registrar: FakeRegistrar(), api: api,
      keys: keys, attester: FakeAttester(), unlocker: unlocker,
      deviceSigner: ring.deviceSigner, holds: ring.holds, unixSeconds: { testNow })
  }

  func testAnswerIsSignedOnlyWithThatAccountsApprovalKeyAfterItsUnlock() async throws {
    let model = model()
    model.apply(bob, .show(challenge))
    api.response = json("{}")

    await model.answer(bob, .approve)

    XCTAssertEqual(unlocker.asked.map(\.account), [bob])
    XCTAssertEqual(unlocker.asked.first?.reason, "Approve this sign-in for bob @ b")
    let sent = try XCTUnwrap(api.sent(to: answerPath).first)
    XCTAssertEqual(api.sent.count, 1)
    XCTAssertEqual(sent.host, bob.host)
    for (tag, signs) in [("aB", true), ("dB", false), ("aA", false), ("dA", false)] {
      XCTAssertEqual(
        verifies(sent, with: ring.publicKey(tag), userID: bob.userID, unixSeconds: testNow), signs,
        "signed with \(tag)")
    }
    XCTAssertNil(model.state(bob).challenge)
    XCTAssertEqual(model.state(bob).status, "Approved.")
  }

  func testNotMeSendsADenyWithReasonNotMe() async throws {
    let model = model()
    model.apply(alice, .show(challenge))
    api.response = json("{}")

    await model.answer(alice, .notMe)

    let sent = try XCTUnwrap(api.sent(to: answerPath).first)
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: sent.body) as? [String: String],
      ["challenge_id": challenge.id, "decision": "deny", "reason": "not_me"])
    XCTAssertEqual(unlocker.asked.first?.reason, "Report this sign-in for alice @ a as not you")
    XCTAssertEqual(model.state(alice).status, "Denied and reported as not you.")
  }

  func testAlreadyAnsweredOrExpiredIsShownAndNotRetried() async {
    for (status, text) in [
      (409, "The server says this sign-in request was already answered or has expired."),
      (404, "The server does not know this sign-in request."),
    ] {
      api = FakeDeviceAPI()
      let model = model()
      model.apply(alice, .show(challenge))
      api.response = json(#"{"error":"not_pending"}"#, status: status)

      await model.answer(alice, .deny)

      XCTAssertEqual(api.sent(to: answerPath).count, 1, "HTTP \(status)")
      XCTAssertNil(model.state(alice).challenge)
      XCTAssertEqual(model.state(alice).status, text)
    }
  }

  func testCancelledUnlockSendsNothing() async {
    let model = model()
    model.apply(alice, .show(challenge))
    unlocker.error = UnlockError.cancelled

    await model.answer(alice, .approve)

    XCTAssertEqual(api.sent.count, 0)
    XCTAssertEqual(model.state(alice).challenge, challenge)
    XCTAssertNil(model.state(alice).status)
  }

  func testLostApprovalKeyIsShownAndNothingIsSent() async {
    ring.keys["aA"] = nil
    let model = model()
    model.apply(alice, .show(challenge))

    await model.answer(alice, .approve)

    XCTAssertEqual(api.sent.count, 0)
    XCTAssertEqual(model.state(alice).keyLost, .approvalKey)
    XCTAssertNil(model.state(alice).challenge)
  }

  func testForegroundFindsLostKeysPerAccount() {
    ring.keys["dB"] = nil
    let model = model()

    model.foreground()
    model.stopPolling()

    XCTAssertNil(model.state(alice).keyLost)
    XCTAssertEqual(model.state(bob).keyLost, .deviceKey)
  }

  func testUpdateRequiredUntilThatServersNextSuccessfulPoll() {
    let model = model()
    model.apply(alice, .updateRequired)
    XCTAssertTrue(model.updateRequired)
    model.apply(alice, .failed("offline"))
    XCTAssertTrue(model.updateRequired)
    model.apply(bob, .noChange)
    XCTAssertTrue(model.updateRequired)
    model.apply(alice, .noChange)
    XCTAssertFalse(model.updateRequired)
  }

  func testAnswerAnswered426SetsUpdateRequired() async {
    let model = model()
    model.apply(alice, .show(challenge))
    api.response = .updateRequired

    await model.answer(alice, .approve)

    XCTAssertTrue(model.state(alice).updateRequired)
    XCTAssertEqual(model.state(alice).challenge, challenge)
  }

  func testWithdrawnChallengeIsHidden() {
    let model = model()
    model.apply(alice, .show(challenge))
    model.apply(alice, .withdrawn(challenge.id))
    XCTAssertNil(model.state(alice).challenge)
    XCTAssertEqual(model.state(alice).status, "The sign-in request is no longer pending.")
  }

  /// One server never answers; the other's request still shows.
  func testADeadServerDoesNotStallOtherAccounts() async throws {
    let challenge = challenge
    let deadHost = alice.host
    api.respond = { request in
      if request.host == deadHost {
        try? await Task.sleep(for: .seconds(3600))
        return .networkError("cancelled")
      }
      switch request.path {
      case pendingPath: return json(#"{"challenge_ids":["\#(challenge.id)"],"poll_interval":1}"#)
      default:
        return json(
          #"{"challenge_id":"\#(challenge.id)","username":"bob","ipaddr":"203.0.113.7","#
            + #""pushinfo":"Application=Wiki","type":"authentik Login request","#
            + #""created":\#(testNow),"expires":\#(testNow + 60)}"#)
      }
    }
    let model = model()

    model.startPolling()
    defer { model.stopPolling() }
    for _ in 0..<50 where model.state(bob).challenge == nil {
      try await Task.sleep(for: .milliseconds(100))
    }

    XCTAssertEqual(model.state(bob).challenge, challenge)
    XCTAssertNil(model.state(alice).challenge)
    XCTAssertEqual(api.sent.filter { $0.host == alice.host }.count, 1, "alice's poll hangs")
  }
}

@MainActor
final class ApprovalsPollTests: XCTestCase {
  let account = Account(
    host: "a.example.org", userID: "DUAAAAAAAAAAAAAAAAAAAAAAAAAA", unlockMode: .biometryOnly,
    keys: KeyTags(device: "dA", approval: "aA"), label: "alice")

  func approvals(_ api: FakeDeviceAPI, ring: KeyRing) -> Approvals {
    Approvals(
      account: account, api: api, deviceSigner: { try ring.deviceSigner(self.account.keys) },
      unixSeconds: { testNow })
  }

  func testPollAndFetchAreSignedWithTheDeviceKey() async throws {
    let ring = KeyRing([account])
    let api = FakeDeviceAPI()
    api.respond = { request in
      request.path == pendingPath
        ? json(#"{"challenge_ids":["X"],"poll_interval":90}"#)
        : json(
          #"{"challenge_id":"X","username":"u","ipaddr":"198.51.100.1","#
            + #""pushinfo":"Domain=d.example&Application=My+Wiki%21","type":"t","#
            + #""created":1,"expires":2}"#)
    }

    let poll = await approvals(api, ring: ring).poll(shownID: nil)

    XCTAssertEqual(
      poll,
      Poll(
        update: .show(
          Challenge(
            id: "X", username: "u", ipaddr: "198.51.100.1",
            pushinfo: [
              PushInfoField(name: "Domain", value: "d.example"),
              PushInfoField(name: "Application", value: "My Wiki!"),
            ], type: "t", created: 1, expires: 2)),
        nextSeconds: 60))
    XCTAssertEqual(api.sent.map(\.path), [pendingPath, challengePath])
    XCTAssertEqual(
      api.sent.map { String(decoding: $0.body, as: UTF8.self) }, ["{}", #"{"challenge_id":"X"}"#])
    for sent in api.sent {
      XCTAssertTrue(
        verifies(sent, with: ring.publicKey("dA"), userID: account.userID, unixSeconds: testNow))
    }
  }

  func testShownChallengeGoneFromPendingIsWithdrawn() async {
    let api = FakeDeviceAPI()
    api.response = json(#"{"challenge_ids":[],"poll_interval":5}"#)
    let poll = await approvals(api, ring: KeyRing([account])).poll(shownID: "X")
    XCTAssertEqual(poll, Poll(update: .withdrawn("X"), nextSeconds: 5))
  }

  func testLostDeviceKeySendsNothing() async {
    let api = FakeDeviceAPI()
    let poll = await approvals(api, ring: KeyRing()).poll(shownID: nil)
    XCTAssertEqual(poll.update, .keyLost(.deviceKey))
    XCTAssertEqual(api.sent.count, 0)
  }

  func test426IsUpdateRequired() async {
    let api = FakeDeviceAPI()
    api.response = deviceResponse(
      status: 426, body: Data(#"{"error":"app_update_required","min_version":5}"#.utf8))
    let approvals = approvals(api, ring: KeyRing([account]))
    let poll = await approvals.poll(shownID: nil)
    let removal = await approvals.remove()
    XCTAssertEqual(poll.update, .updateRequired)
    XCTAssertEqual(removal, .updateRequired)
  }
}

@MainActor
final class RemovalTests: XCTestCase {
  let alice = account(1)
  let bob = account(2)

  /// Saves accounts, logging each save in `log`.
  final class LoggingStore: AccountStore {
    var accounts: [Account]
    let log: EventLog

    init(_ accounts: [Account], log: EventLog) {
      self.accounts = accounts
      self.log = log
    }

    func load() throws -> [Account] { accounts }
    func save(_ accounts: [Account]) throws {
      log.events.append("saved accounts")
      self.accounts = accounts
    }
  }

  final class EventLog {
    var events: [String] = []
  }

  /// A server answering `response` to every request, logged in `log`.
  func server(_ response: DeviceResponse, _ log: EventLog) -> FakeDeviceAPI {
    let api = FakeDeviceAPI()
    api.respond = { request in
      log.events.append("sent \(request.path)")
      return response
    }
    return api
  }

  lazy var ring = KeyRing([alice, bob])
  lazy var pending = MemoryPendingRemovalStore()

  func model(_ store: any AccountStore, _ api: FakeDeviceAPI, _ keys: FakeKeyMaker) -> AppModel {
    let ring = ring
    return AppModel(
      store: store, pending: pending, registrar: FakeRegistrar(), api: api, keys: keys,
      attester: FakeAttester(), unlocker: FakeUnlocker(ring), deviceSigner: ring.deviceSigner,
      holds: ring.holds, deleteKey: { ring.keys[$0] = nil }, unixSeconds: { testNow })
  }

  func testServerFirstThenAccountThenKeys() async throws {
    for status in [200, 404] {
      let log = EventLog()
      let api = server(json("{}", status: status), log)
      let store = LoggingStore([alice, bob], log: log)
      let keys = FakeKeyMaker()
      let model = model(store, api, keys)

      await model.remove(alice)

      XCTAssertEqual(log.events, ["sent \(removePath)", "saved accounts"], "HTTP \(status)")
      XCTAssertEqual(store.accounts, [bob])
      XCTAssertEqual(keys.deleted, [alice.keys])
      XCTAssertEqual(model.accounts, [bob])
      XCTAssertEqual(model.message, "Removed account 1.")
    }
  }

  func testServerNotToldKeepsEverythingAndOffersRemoveAnyway() async {
    for response in [
      DeviceResponse.networkError("offline"), json(#"{"error":"internal"}"#, status: 500),
      json(#"{"error":"unauthorized"}"#, status: 401),
    ] {
      let log = EventLog()
      let api = server(response, log)
      let store = LoggingStore([alice, bob], log: log)
      let keys = FakeKeyMaker()
      let model = model(store, api, keys)

      await model.remove(alice)

      XCTAssertEqual(log.events, ["sent \(removePath)"], "\(response)")
      XCTAssertEqual(keys.deleted, [])
      XCTAssertEqual(model.accounts, [alice, bob])
      XCTAssertEqual(model.serverNotTold?.account, alice)

      model.removeAnyway(alice)

      XCTAssertEqual(store.accounts, [bob])
      XCTAssertEqual(keys.deleted, [])
      XCTAssertFalse(ring.holds(alice.keys.approval))
      XCTAssertTrue(ring.holds(alice.keys.device), "kept until the server confirms")
      XCTAssertEqual(
        pending.removals,
        [PendingRemoval(host: alice.host, userID: alice.userID, deviceKey: alice.keys.device)])
      XCTAssertNil(model.serverNotTold)
      ring = KeyRing([alice, bob])
      pending = MemoryPendingRemovalStore()
    }
  }

  func testRemoving426KeepsTheAccount() async {
    let api = server(.updateRequired, EventLog())
    let store = MemoryAccountStore([alice])
    let keys = FakeKeyMaker()
    let model = model(store, api, keys)

    await model.remove(alice)

    XCTAssertEqual(store.accounts, [alice])
    XCTAssertEqual(keys.deleted, [])
    XCTAssertNil(model.serverNotTold)
    XCTAssertTrue(model.state(alice).updateRequired)
  }

  func testLostDeviceKeyEndsInRemoveAnyway() async {
    let api = FakeDeviceAPI()
    let store = MemoryAccountStore([alice])
    let ring = KeyRing([alice])
    ring.keys[alice.keys.device] = nil
    let model = AppModel(
      store: store, pending: MemoryPendingRemovalStore(), registrar: FakeRegistrar(), api: api,
      keys: FakeKeyMaker(), attester: FakeAttester(),
      unlocker: FakeUnlocker(ring), deviceSigner: ring.deviceSigner, holds: ring.holds,
      unixSeconds: { testNow })

    await model.remove(alice)

    XCTAssertEqual(api.sent.count, 0)
    XCTAssertEqual(
      model.serverNotTold, NotTold(account: alice, reason: "its device key is gone from this phone")
    )
  }

  func testRemovingTheLastAccountReturnsToEnrollment() async {
    let api = FakeDeviceAPI()
    api.response = json("{}")
    let model = model(MemoryAccountStore([alice]), api, FakeKeyMaker())
    XCTAssertEqual(model.screen, .accounts)

    await model.remove(alice)

    XCTAssertEqual(model.screen, .enroll)
  }
}
