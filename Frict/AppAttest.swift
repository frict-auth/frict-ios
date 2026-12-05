import CryptoKit
import DeviceCheck
import Foundation

/// Apple App Attest, as `DCAppAttestService` offers it: key IDs are base64.
@MainActor
protocol AppAttester {
  func generateKey() async throws -> String
  func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
  func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

enum AppAttestError: Error, Equatable {
  case unsupported
  case noResult
  case badKeyID(String)
}

/// App Attest on a real iPhone. DeviceCheck calls back on its own queue, so the callbacks are
/// `@Sendable`, not main-actor isolated.
struct DeviceCheckAttester: AppAttester {
  func generateKey() async throws -> String {
    guard DCAppAttestService.shared.isSupported else { throw AppAttestError.unsupported }
    return try await withCheckedThrowingContinuation { done in
      DCAppAttestService.shared.generateKey { @Sendable in done.resume(with: result($0, $1)) }
    }
  }

  func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
    try await withCheckedThrowingContinuation { done in
      DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash) { @Sendable in
        done.resume(with: result($0, $1))
      }
    }
  }

  func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
    try await withCheckedThrowingContinuation { done in
      DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash) {
        @Sendable in
        done.resume(with: result($0, $1))
      }
    }
  }
}

private func result<T>(_ value: T?, _ error: (any Error)?) -> Result<T, any Error> {
  if let value { return .success(value) }
  return .failure(error ?? AppAttestError.noResult)
}

#if !(DEBUG && targetEnvironment(simulator))
  @MainActor func platformAttester() -> any AppAttester { DeviceCheckAttester() }
#endif

/// The enroll body's `app_attest`, its fields base64url.
struct AppAttestProof: Equatable {
  let keyID: String
  let attestation: String
  let assertion: String
}

/// What the App Attest key asserts at enrollment, joined by "\n" (frict-server
/// docs/device-protocol.md, `enroll`).
func appAttestClientData(userID: String, code: String, deviceKey: String, approvalKey: String)
  -> Data
{
  Data("frict-app-attest-enroll-v1\n\(userID)\n\(code)\n\(deviceKey)\n\(approvalKey)".utf8)
}

/// A new App Attest key, attested over the activation code and asserting this enrollment's
/// user ID, code and both public keys.
@MainActor
func attestEnrollment(
  _ attester: any AppAttester, userID: String, code: String, keys: EnrollmentKeys
) async throws -> AppAttestProof {
  let keyID = try await attester.generateKey()
  guard let rawKeyID = Data(base64Encoded: keyID) else { throw AppAttestError.badKeyID(keyID) }
  let attestation = try await attester.attestKey(keyID, clientDataHash: sha256(Data(code.utf8)))
  let clientData = appAttestClientData(
    userID: userID, code: code, deviceKey: base64URL(keys.deviceKey),
    approvalKey: base64URL(keys.approvalKey))
  let assertion = try await attester.generateAssertion(
    keyID, clientDataHash: sha256(clientData))
  return AppAttestProof(
    keyID: base64URL(rawKeyID), attestation: base64URL(attestation),
    assertion: base64URL(assertion))
}

func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
