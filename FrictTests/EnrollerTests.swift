import CryptoKit
import XCTest

@testable import Frict

@MainActor
final class EnrollerTests: XCTestCase {
  let now: Int64 = 1_762_345_678
  let tags = KeyTags(device: "dev-tag", approval: "appr-tag")

  func enroller(
    _ keys: FakeKeyMaker, _ store: MemoryAccountStore, _ api: FakeDeviceAPI,
    attester: FakeAttester = FakeAttester()
  ) -> Enroller {
    Enroller(
      keys: keys, attester: attester, store: store, api: api, unixSeconds: { self.now },
      newTags: { self.tags })
  }

  func testEnrollSendsTheDeviceKeySignedRequestAndSavesTheAccount() async throws {
    let (keys, store, api, attester) = (
      FakeKeyMaker(), MemoryAccountStore(), FakeDeviceAPI(), FakeAttester()
    )

    let result = await enroller(keys, store, api, attester: attester).enroll(
      activationLink(host: "api.example.org:8443"), mode: .biometryOnly)

    let expected = Account(
      host: "api.example.org:8443", userID: userID, unlockMode: .biometryOnly, keys: tags,
      label: "alice @ api.example.org")
    XCTAssertEqual(result, .enrolled(expected))
    XCTAssertEqual(store.accounts, [expected])
    XCTAssertEqual(keys.created.map(\.1), [.biometryOnly])
    XCTAssertEqual(keys.deleted, [])

    let sent = try XCTUnwrap(api.sent.first)
    XCTAssertEqual(api.sent.count, 1)
    XCTAssertEqual(sent.host, "api.example.org:8443")
    XCTAssertEqual(sent.path, "/device/v1/enroll")
    let deviceKey = base64URL(keys.device.publicKey.derRepresentation)
    let approvalKey = base64URL(keys.approval.publicKey.derRepresentation)
    var body = try XCTUnwrap(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
    let appAttest = try XCTUnwrap(body.removeValue(forKey: "app_attest") as? [String: String])
    XCTAssertEqual(
      body as? [String: String],
      [
        "activation_code": "CODE1234",
        "device_key": deviceKey,
        "approval_key": approvalKey,
        "fid": "no-fid",
      ])
    XCTAssertEqual(
      appAttest,
      [
        "key_id": base64URL(Data(1...32)),
        "attestation": base64URL(Data("attestation".utf8)),
        "assertion": base64URL(Data("assertion".utf8)),
      ])

    XCTAssertEqual(attester.attested.map(\.keyID), [attester.keyID])
    XCTAssertEqual(
      attester.attested.map(\.clientDataHash), [Data(SHA256.hash(data: Data("CODE1234".utf8)))],
      "the attestation must cover the activation code")
    let clientData = "frict-app-attest-enroll-v1\n\(userID)\nCODE1234\n\(deviceKey)\n\(approvalKey)"
    XCTAssertEqual(attester.asserted.map(\.keyID), [attester.keyID])
    XCTAssertEqual(
      attester.asserted.map(\.clientDataHash), [Data(SHA256.hash(data: Data(clientData.utf8)))],
      "the assertion must cover user_id, code and both public keys")

    let prefix = "Frict-P256 \(userID):\(now):"
    XCTAssertTrue(sent.authorization.hasPrefix(prefix), sent.authorization)
    let signature = try P256.Signing.ECDSASignature(
      derRepresentation: base64URLDecoded(String(sent.authorization.dropFirst(prefix.count))))
    let signed = Data("frict-device-v1\n\(userID)\n\(now)\n/device/v1/enroll\n".utf8) + sent.body
    XCTAssertTrue(
      keys.device.publicKey.isValidSignature(signature, for: signed),
      "the enroll signature must cover user_id, time, path and body")
  }

  func testTenthAccountIsAccepted() async {
    let store = MemoryAccountStore((0..<9).map { account($0) })
    let result = await enroller(FakeKeyMaker(), store, FakeDeviceAPI()).enroll(
      activationLink(), mode: .biometryOrPasscode)
    guard case .enrolled = result else { return XCTFail("\(result)") }
    XCTAssertEqual(store.accounts.count, maxAccounts)
  }

  func testEleventhAccountIsRefusedBeforeKeysOrRequest() async {
    let (keys, api) = (FakeKeyMaker(), FakeDeviceAPI())
    let store = MemoryAccountStore((0..<10).map { account($0) })

    let result = await enroller(keys, store, api).enroll(
      activationLink(), mode: .biometryOrPasscode)

    XCTAssertEqual(result, .tooManyAccounts)
    XCTAssertTrue(keys.created.isEmpty, "no keys may be made for a refused account")
    XCTAssertTrue(api.sent.isEmpty, "the activation code must stay unspent")
    XCTAssertEqual(store.accounts.count, 10)
  }

  func testSameUserOnSameHostIsRefused() async {
    let existing = Account(
      host: "API.example.org", userID: userID, unlockMode: .biometryOnly,
      keys: KeyTags(device: "d", approval: "a"), label: "work")
    let (keys, api) = (FakeKeyMaker(), FakeDeviceAPI())
    let result = await enroller(keys, MemoryAccountStore([existing]), api).enroll(
      activationLink(), mode: .biometryOrPasscode)
    XCTAssertEqual(result, .alreadyEnrolled)
    XCTAssertTrue(keys.created.isEmpty)
    XCTAssertTrue(api.sent.isEmpty)
  }

  func testNotALinkMakesNoKeys() async {
    let keys = FakeKeyMaker()
    let result = await enroller(keys, MemoryAccountStore(), FakeDeviceAPI()).enroll(
      "https://enroll?code=C", mode: .biometryOrPasscode)
    XCTAssertEqual(result, .notAnActivationLink)
    XCTAssertTrue(keys.created.isEmpty)
  }

  func testRefusalDeletesTheNewKeysAndSavesNothing() async {
    let (keys, store, api) = (FakeKeyMaker(), MemoryAccountStore(), FakeDeviceAPI())
    api.response = .ok(status: 401, body: Data(#"{"error":"unauthorized"}"#.utf8))
    let result = await enroller(keys, store, api).enroll(
      activationLink(), mode: .biometryOrPasscode)
    XCTAssertEqual(result, .rejected(status: 401))
    XCTAssertEqual(keys.deleted, [tags])
    XCTAssertTrue(store.accounts.isEmpty)
  }

  func testA401RefusalNamesItsPossibleCausesWithoutTheStatus() {
    XCTAssertEqual(
      describe(.rejected(status: 401)),
      "The server refused this phone. The code may have expired or already been used, or the "
        + "server may not accept this app. Ask the server's administrator, or start enrollment "
        + "again for a new code.")
    for status in [400, 500, 503] {
      XCTAssertEqual(
        describe(.rejected(status: status)),
        "The server refused the enrollment (HTTP \(status)).")
    }
  }

  func testAttestationFailureDeletesTheNewKeysAndSendsNothing() async {
    let (keys, store, api, attester) = (
      FakeKeyMaker(), MemoryAccountStore(), FakeDeviceAPI(), FakeAttester()
    )
    attester.error = AppAttestError.unsupported
    let result = await enroller(keys, store, api, attester: attester).enroll(
      activationLink(), mode: .biometryOrPasscode)
    XCTAssertEqual(result, .attestationFailed("unsupported"))
    XCTAssertEqual(keys.deleted, [tags])
    XCTAssertTrue(api.sent.isEmpty)
    XCTAssertTrue(store.accounts.isEmpty)
  }

  func testUpdateRequiredDeletesTheNewKeysAndSavesNothing() async {
    let (keys, store, api) = (FakeKeyMaker(), MemoryAccountStore(), FakeDeviceAPI())
    api.response = .updateRequired
    let result = await enroller(keys, store, api).enroll(
      activationLink(), mode: .biometryOrPasscode)
    XCTAssertEqual(result, .updateRequired)
    XCTAssertEqual(describe(result), "Update Frict: this server needs a newer version of the app.")
    XCTAssertEqual(keys.deleted, [tags])
    XCTAssertTrue(store.accounts.isEmpty)
  }

  func testNoUsernameFallsBackToHostAndUserID() async {
    let (store, api) = (MemoryAccountStore(), FakeDeviceAPI())
    api.response = .ok(status: 200, body: Data("{}".utf8))
    _ = await enroller(FakeKeyMaker(), store, api).enroll(
      activationLink(), mode: .biometryOrPasscode)
    XCTAssertEqual(store.accounts.first?.label, "api.example.org · DUABCDEF")
  }

  func testNamingReplacesOnlyThatAccountsLabel() throws {
    let store = MemoryAccountStore([account(0), account(1)])
    let named = try nameAccount(account(1), edited: "  Work  ", store: store)
    XCTAssertEqual(named.label, "Work")
    XCTAssertEqual(store.accounts.map(\.label), ["account 0", "Work"])
    XCTAssertEqual(try nameAccount(named, edited: "   ", store: store).label, "Work")
  }
}

final class LabelTests: XCTestCase {
  func testDefaultLabelIsUsernameAtHostname() {
    XCTAssertEqual(
      defaultLabel(username: " alice ", host: "api.example.org:8443", userID: userID),
      "alice @ api.example.org")
  }

  func testLabelsAreCappedAt64Characters() {
    let long = String(repeating: "é", count: 70)
    XCTAssertEqual(chosenLabel(long, default: "x").count, 64)
    XCTAssertEqual(defaultLabel(username: long, host: "h", userID: userID).count, 64)
    XCTAssertEqual(chosenLabel("", default: "fallback"), "fallback")
  }
}

final class DeviceResponseTests: XCTestCase {
  func test426AppUpdateRequired() {
    let body = Data(#"{"error":"app_update_required","min_version":5}"#.utf8)
    XCTAssertEqual(deviceResponse(status: 426, body: body), .updateRequired)
    XCTAssertEqual(
      deviceResponse(status: 426, body: Data("{}".utf8)), .ok(status: 426, body: Data("{}".utf8)))
  }

  func testAppVersionIsTheBuildNumber() {
    XCTAssertEqual(bundleAppVersion(["CFBundleVersion": "1"]), "1")
    XCTAssertEqual(bundleAppVersion(), Bundle.main.infoDictionary?["CFBundleVersion"] as? String)
  }
}
