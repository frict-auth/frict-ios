import Foundation
import Security

let maxAccounts = 10
let maxLabelLength = 64

/// One enrolled user: the API host that enrolled it, what unlocks its approval_key, where its
/// keys are, and the label it is shown by, which stays on this phone.
struct Account: Codable, Equatable {
  let host: String
  let userID: String
  let unlockMode: UnlockMode
  let keys: KeyTags
  var label: String

  func isFor(host: String, userID: String) -> Bool {
    self.host.caseInsensitiveCompare(host) == .orderedSame && self.userID == userID
  }
}

/// The accounts on this phone, in the order they were enrolled.
protocol AccountStore {
  func load() throws -> [Account]
  func save(_ accounts: [Account]) throws
}

enum AccountStoreError: Error, Equatable {
  case keychain(OSStatus)
}

/// Accounts as one JSON keychain item that never leaves this device.
struct KeychainAccountStore: AccountStore {
  var service = "app.frict.ios.accounts"

  func load() throws -> [Account] { try KeychainJSON(service: service, item: "accounts").load() }
  func save(_ accounts: [Account]) throws {
    try KeychainJSON(service: service, item: "accounts").save(accounts)
  }
}

/// One JSON keychain item, not synced to iCloud and not restored to another phone.
struct KeychainJSON {
  let service: String
  let item: String

  private var query: [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: item,
      kSecAttrSynchronizable: false,
    ]
  }

  /// The saved values; none if nothing was saved.
  func load<T: Decodable>() throws -> [T] {
    var found: CFTypeRef?
    let status = SecItemCopyMatching(
      query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
    switch status {
    case errSecItemNotFound: return []
    case errSecSuccess:
      return try JSONDecoder().decode([T].self, from: found as? Data ?? Data())
    default: throw AccountStoreError.keychain(status)
    }
  }

  func save<T: Encodable>(_ values: [T]) throws {
    let data = try JSONEncoder().encode(values)
    var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(
        query.merging([
          kSecValueData: data,
          kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw AccountStoreError.keychain(status) }
  }
}

/// `<username> @ <hostname>`, or `<hostname> · <first 8 characters of user ID>` without a
/// username.
func defaultLabel(username: String, host: String, userID: String) -> String {
  let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
  return capLabel(
    name.isEmpty ? "\(hostname(host)) · \(userID.prefix(8))" : "\(name) @ \(hostname(host))")
}

/// What the person enrolling typed, trimmed and capped; `default` if they left it empty.
func chosenLabel(_ edited: String, default: String) -> String {
  let trimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
  return capLabel(trimmed.isEmpty ? `default` : trimmed)
}

/// `s` cut to `maxLabelLength` characters, never inside one.
func capLabel(_ s: String) -> String {
  String(s.prefix(maxLabelLength))
}

private func hostname(_ host: String) -> Substring {
  host.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)[0]
}
