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

@MainActor
final class FakeDeviceAPI: DeviceAPI {
  var response = DeviceResponse.ok(status: 200, body: Data(#"{"username":"alice"}"#.utf8))
  var sent: [SentRequest] = []

  func post(host: String, path: String, body: Data, authorization: String) async
    -> DeviceResponse
  {
    sent.append(SentRequest(host: host, path: path, body: body, authorization: authorization))
    return response
  }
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
