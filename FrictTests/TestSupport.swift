import CryptoKit
import Foundation

@testable import Frict

func base64URLDecoded(_ s: String) -> Data {
  var b64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  b64 += String(repeating: "=", count: (4 - b64.count % 4) % 4)
  return Data(base64Encoded: b64)!
}

let userID = "DUABCDEFGHIJKLMNOPQRSTUVWXYZ"

func activationLink(
  host: String = "api.example.org", userID: String = userID, code: String = "CODE1234"
) -> String {
  "frict://enroll?code=\(code)&host=\(host)&user_id=\(userID)"
}

/// Software P-256 keys from CryptoKit, recording what was made and deleted.
final class FakeKeyMaker: KeyMaker {
  let device = P256.Signing.PrivateKey()
  let approval = P256.Signing.PrivateKey()
  var created: [(KeyTags, UnlockMode)] = []
  var deleted: [KeyTags] = []

  func create(_ tags: KeyTags, mode: UnlockMode) throws -> EnrollmentKeys {
    created.append((tags, mode))
    let device = device
    return EnrollmentKeys(
      deviceKey: device.publicKey.derRepresentation,
      approvalKey: approval.publicKey.derRepresentation,
      deviceSigner: { try device.signature(for: $0).derRepresentation })
  }

  func delete(_ tags: KeyTags) { deleted.append(tags) }
}

final class MemoryAccountStore: AccountStore {
  var accounts: [Account]

  init(_ accounts: [Account] = []) { self.accounts = accounts }

  func load() throws -> [Account] { accounts }
  func save(_ accounts: [Account]) throws { self.accounts = accounts }
}

struct SentRequest {
  let host: String
  let path: String
  let body: Data
  let authorization: String
}

/// Answers `response`, or what `respond` returns for the request when set.
@MainActor
final class FakeDeviceAPI: DeviceAPI {
  var response = DeviceResponse.ok(status: 200, body: Data(#"{"username":"alice"}"#.utf8))
  var respond: ((SentRequest) async -> DeviceResponse)?
  var sent: [SentRequest] = []

  func post(host: String, path: String, body: Data, authorization: String) async
    -> DeviceResponse
  {
    let request = SentRequest(host: host, path: path, body: body, authorization: authorization)
    sent.append(request)
    return await respond?(request) ?? response
  }

  func sent(to path: String) -> [SentRequest] { sent.filter { $0.path == path } }
}

func json(_ body: String, status: Int = 200) -> DeviceResponse {
  .ok(status: status, body: Data(body.utf8))
}

/// Software keys by keychain tag, standing in for the keychain.
final class KeyRing {
  var keys: [String: P256.Signing.PrivateKey] = [:]

  init(_ accounts: [Account] = []) {
    for account in accounts { add(account.keys) }
  }

  func add(_ tags: KeyTags) {
    keys[tags.device] = P256.Signing.PrivateKey()
    keys[tags.approval] = P256.Signing.PrivateKey()
  }

  func publicKey(_ tag: String) -> P256.Signing.PublicKey { keys[tag]!.publicKey }

  func holds(_ tag: String) -> Bool { keys[tag] != nil }

  func signer(_ tag: String) throws -> Signer {
    guard let key = keys[tag] else { throw KeyError.notFound(tag) }
    return { try key.signature(for: $0).derRepresentation }
  }

  func deviceSigner(_ tags: KeyTags) throws -> Signer {
    guard holds(tags.device) else { throw KeyLost(key: .deviceKey) }
    return try signer(tags.device)
  }
}

/// Unlocks the approval_key in a KeyRing, recording each request.
@MainActor
final class FakeUnlocker: ApprovalUnlocker {
  let ring: KeyRing
  var error: (any Error)?
  var asked: [(account: Account, reason: String)] = []

  init(_ ring: KeyRing) { self.ring = ring }

  func unlock(_ account: Account, reason: String) async throws -> Signer {
    asked.append((account, reason))
    if let error { throw error }
    guard ring.holds(account.keys.approval) else { throw KeyLost(key: .approvalKey) }
    return try ring.signer(account.keys.approval)
  }
}

/// The DER signature in an Authorization header, and whether it signs `path` and `body` for
/// `userID` at `unixSeconds` under `key`.
func verifies(
  _ request: SentRequest, with key: P256.Signing.PublicKey, userID: String, unixSeconds: Int64
) -> Bool {
  let prefix = "Frict-P256 \(userID):\(unixSeconds):"
  guard request.authorization.hasPrefix(prefix),
    let signature = try? P256.Signing.ECDSASignature(
      derRepresentation: base64URLDecoded(String(request.authorization.dropFirst(prefix.count))))
  else { return false }
  return key.isValidSignature(
    signature,
    for: signedBytes(
      userID: userID, unixSeconds: unixSeconds, path: request.path, body: request.body))
}

func account(_ i: Int, host: String = "api.example.org") -> Account {
  Account(
    host: host, userID: "DU-test-\(i)", unlockMode: .biometryOrPasscode,
    keys: KeyTags(device: "d\(i)", approval: "a\(i)"), label: "account \(i)")
}

/// Records what App Attest is asked for and answers with placeholders.
@MainActor
final class FakeAttester: AppAttester {
  let keyID: String
  var error: (any Error)?
  var attested: [(keyID: String, clientDataHash: Data)] = []
  var asserted: [(keyID: String, clientDataHash: Data)] = []

  init(keyID: String = Data(1...32).base64EncodedString()) { self.keyID = keyID }

  func generateKey() async throws -> String {
    if let error { throw error }
    return keyID
  }

  func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
    attested.append((keyID, clientDataHash))
    return Data("attestation".utf8)
  }

  func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
    asserted.append((keyID, clientDataHash))
    return Data("assertion".utf8)
  }
}

final class MemoryPendingRemovalStore: PendingRemovalStore {
  var removals: [PendingRemoval]
  var failSaves = false

  init(_ removals: [PendingRemoval] = []) { self.removals = removals }

  func load() throws -> [PendingRemoval] { removals }
  func save(_ removals: [PendingRemoval]) throws {
    if failSaves { throw AccountStoreError.keychain(-1) }
    self.removals = removals
  }
}

/// Records registrations; `report` plays FCM reporting an FID.
@MainActor
final class FakeRegistrar: PushRegistrar {
  var registrations = 0
  var unregistrations = 0
  var onFID: (@MainActor (String) -> Void)?

  func register(onFID: @escaping @MainActor (String) -> Void) {
    registrations += 1
    self.onFID = onFID
  }

  func apnsToken(_ token: Data) {}
  func unregister() { unregistrations += 1 }
}

/// Waits up to 5 s for `condition`.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
  for _ in 0..<500 {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return condition()
}
