import Foundation
import LocalAuthentication
import Security

/// What unlocks an account's approval_key, fixed when the key is made: changing it means
/// enrolling again.
enum UnlockMode: String, Codable, CaseIterable {
  /// Face ID, Touch ID or the device passcode. The default.
  case biometryOrPasscode
  /// Face ID or Touch ID as enrolled when the key was made.
  case biometryOnly

  var title: String {
    switch self {
    case .biometryOrPasscode: "Face ID, Touch ID or passcode"
    case .biometryOnly: "Face ID or Touch ID only"
    }
  }
}

/// The device_key signs background requests; the approval_key signs answers only.
enum KeyRole {
  case device
  case approval
}

/// How a Secure Enclave key is protected: its access-control flags and keychain accessibility.
struct KeySpec: Equatable {
  let flags: SecAccessControlCreateFlags
  let accessibility: String
}

/// The Secure Enclave key for `role`. With no LAContext reuse window, the Secure Enclave asks
/// for the user on every signature with a user-presence or biometry key.
func keySpec(_ role: KeyRole, _ mode: UnlockMode) -> KeySpec {
  switch (role, mode) {
  case (.device, _):
    KeySpec(
      flags: [.privateKeyUsage],
      accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
  case (.approval, .biometryOrPasscode):
    KeySpec(
      flags: [.privateKeyUsage, .userPresence],
      accessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String)
  case (.approval, .biometryOnly):
    KeySpec(
      flags: [.privateKeyUsage, .biometryCurrentSet],
      accessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String)
  }
}

/// Where one account's two keys live in the keychain (kSecAttrApplicationTag).
struct KeyTags: Codable, Hashable {
  let device: String
  let approval: String

  static func random() -> KeyTags {
    let id = UUID().uuidString
    return KeyTags(device: "app.frict.ios.device.\(id)", approval: "app.frict.ios.approval.\(id)")
  }
}

/// A new device_key and approval_key: public keys as SubjectPublicKeyInfo DER.
struct EnrollmentKeys {
  let deviceKey: Data
  let approvalKey: Data
  let deviceSigner: Signer
}

protocol KeyMaker {
  /// Makes both keys at `tags`; `mode` unlocks the approval_key.
  func create(_ tags: KeyTags, mode: UnlockMode) throws -> EnrollmentKeys
  func delete(_ tags: KeyTags)
}

enum KeyError: Error, Equatable {
  case notCreated(String)
  case notFound(String)
}

/// Keys in the Secure Enclave: never exportable, usable only on this device.
struct SecureEnclaveKeyMaker: KeyMaker {
  func create(_ tags: KeyTags, mode: UnlockMode) throws -> EnrollmentKeys {
    let device = try secureEnclaveKey(tags.device, keySpec(.device, mode))
    do {
      let approval = try secureEnclaveKey(tags.approval, keySpec(.approval, mode))
      return EnrollmentKeys(
        deviceKey: try spki(device), approvalKey: try spki(approval),
        deviceSigner: secKeySigner(device))
    } catch {
      delete(tags)
      throw error
    }
  }

  func delete(_ tags: KeyTags) { deleteKeys(tags) }

  private func secureEnclaveKey(_ tag: String, _ spec: KeySpec) throws -> SecKey {
    var error: Unmanaged<CFError>?
    guard
      let access = SecAccessControlCreateWithFlags(
        nil, spec.accessibility as CFString, spec.flags, &error)
    else { throw KeyError.notCreated(describe(error)) }
    return try createKey([
      kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeySizeInBits: 256,
      kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
      kSecPrivateKeyAttrs: [
        kSecAttrIsPermanent: true,
        kSecAttrApplicationTag: Data(tag.utf8),
        kSecAttrAccessControl: access,
      ],
    ])
  }
}

#if DEBUG && targetEnvironment(simulator)
  /// The simulator has no Secure Enclave. Debug simulator builds keep both keys in the
  /// software keychain, with no user check: only this guard's builds can reach it.
  func platformKeyMaker() -> any KeyMaker { SoftwareKeyMaker() }

  struct SoftwareKeyMaker: KeyMaker {
    func create(_ tags: KeyTags, mode: UnlockMode) throws -> EnrollmentKeys {
      let device = try softwareKey(tags.device)
      do {
        let approval = try softwareKey(tags.approval)
        return EnrollmentKeys(
          deviceKey: try spki(device), approvalKey: try spki(approval),
          deviceSigner: secKeySigner(device))
      } catch {
        delete(tags)
        throw error
      }
    }

    func delete(_ tags: KeyTags) { deleteKeys(tags) }

    private func softwareKey(_ tag: String) throws -> SecKey {
      try createKey([
        kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits: 256,
        kSecPrivateKeyAttrs: [
          kSecAttrIsPermanent: true,
          kSecAttrApplicationTag: Data(tag.utf8),
          kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ],
      ])
    }
  }
#else
  func platformKeyMaker() -> any KeyMaker { SecureEnclaveKeyMaker() }
#endif

private func createKey(_ attributes: [CFString: Any]) throws -> SecKey {
  var error: Unmanaged<CFError>?
  guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
    throw KeyError.notCreated(describe(error))
  }
  return key
}

/// The private key stored at `tag`; a key that needs the user uses `context`'s authentication.
func storedKey(_ tag: String, context: LAContext? = nil) throws -> SecKey {
  var query: [CFString: Any] = [
    kSecClass: kSecClassKey,
    kSecAttrKeyClass: kSecAttrKeyClassPrivate,
    kSecAttrApplicationTag: Data(tag.utf8),
    kSecReturnRef: true,
  ]
  query[kSecUseAuthenticationContext] = context
  var item: CFTypeRef?
  let status = SecItemCopyMatching(query as CFDictionary, &item)
  guard status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() else {
    throw KeyError.notFound("\(tag): OSStatus \(status)")
  }
  return item as! SecKey
}

/// A Signer over the device_key stored at `tag`.
func storedSigner(_ tag: String) throws -> Signer {
  secKeySigner(try storedKey(tag))
}

func deleteKeys(_ tags: KeyTags) {
  deleteKey(tags.device)
  deleteKey(tags.approval)
}

func deleteKey(_ tag: String) {
  SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: Data(tag.utf8)] as CFDictionary)
}

/// The DER SubjectPublicKeyInfo header of every P-256 public key (RFC 5480).
let p256SPKIHeader = Data([
  0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
  0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
])

/// The SubjectPublicKeyInfo DER of a P-256 private key's public key.
func spki(_ privateKey: SecKey) throws -> Data {
  var error: Unmanaged<CFError>?
  guard let pub = SecKeyCopyPublicKey(privateKey),
    let x963 = SecKeyCopyExternalRepresentation(pub, &error) as Data?, x963.count == 65
  else { throw KeyError.notCreated("public key: \(describe(error))") }
  return p256SPKIHeader + x963
}

private func describe(_ error: Unmanaged<CFError>?) -> String {
  error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown error"
}
