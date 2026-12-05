import Foundation
import LocalAuthentication

/// Unlocks one account's approval_key for one answer.
@MainActor
protocol ApprovalUnlocker {
  /// A signer over `account`'s approval_key once the user has unlocked it as its unlock mode
  /// allows; `reason` is shown in the prompt. Throws `KeyLost` if the keychain no longer
  /// holds the key, `UnlockError.cancelled` if the user backed out.
  func unlock(_ account: Account, reason: String) async throws -> Signer
}

enum UnlockError: Error, Equatable {
  case cancelled
  case failed(String)
}

/// The LocalAuthentication policy for an unlock mode: biometry only, or biometry with the
/// passcode as fallback.
func policy(_ mode: UnlockMode) -> LAPolicy {
  switch mode {
  case .biometryOrPasscode: .deviceOwnerAuthentication
  case .biometryOnly: .deviceOwnerAuthenticationWithBiometrics
  }
}

/// Face ID, Touch ID or the passcode as the account's mode allows, then the approval_key
/// read with that authenticated context, so the Secure Enclave signs without asking again.
struct LocalAuthenticationUnlocker: ApprovalUnlocker {
  func unlock(_ account: Account, reason: String) async throws -> Signer {
    _ = try approvalKey(account, context: nil)
    let context = LAContext()
    let failure: UnlockError? = await withCheckedContinuation { done in
      context.evaluatePolicy(policy(account.unlockMode), localizedReason: reason) {
        @Sendable success, error in
        done.resume(returning: success ? nil : unlockError(error))
      }
    }
    if let failure { throw failure }
    return secKeySigner(try approvalKey(account, context: context))
  }

  private func approvalKey(_ account: Account, context: LAContext?) throws -> SecKey {
    do {
      return try storedKey(account.keys.approval, context: context)
    } catch KeyError.notFound {
      throw KeyLost(key: .approvalKey)
    }
  }
}

private func unlockError(_ error: (any Error)?) -> UnlockError {
  let cancels: [LAError.Code] = [.userCancel, .appCancel, .systemCancel, .userFallback]
  if let error = error as? LAError, cancels.contains(error.code) { return .cancelled }
  return .failed(error?.localizedDescription ?? "not authenticated")
}

#if DEBUG && targetEnvironment(simulator)
  /// The simulator's software approval_key has no user check: see SoftwareKeyMaker.
  func platformUnlocker() -> any ApprovalUnlocker { SoftwareUnlocker() }

  struct SoftwareUnlocker: ApprovalUnlocker {
    func unlock(_ account: Account, reason: String) async throws -> Signer {
      do {
        return try storedSigner(account.keys.approval)
      } catch KeyError.notFound {
        throw KeyLost(key: .approvalKey)
      }
    }
  }
#else
  func platformUnlocker() -> any ApprovalUnlocker { LocalAuthenticationUnlocker() }
#endif

/// The device_key signer of `tags`, or `KeyLost` once the keychain no longer holds it.
func keychainDeviceSigner(_ tags: KeyTags) throws -> Signer {
  do {
    return try storedSigner(tags.device)
  } catch KeyError.notFound {
    throw KeyLost(key: .deviceKey)
  }
}

/// Which of the account's keys the keychain no longer holds, worst first; nil if it holds
/// both. Reading a key reference asks for no user.
func lostKey(_ tags: KeyTags, holds: (String) -> Bool = keychainHolds) -> LostKey? {
  if !holds(tags.device) { return .deviceKey }
  if !holds(tags.approval) { return .approvalKey }
  return nil
}

func keychainHolds(_ tag: String) -> Bool {
  (try? storedKey(tag)) != nil
}
