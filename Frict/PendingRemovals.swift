import Foundation

/// An account removed from this phone while its server could not be told. Only what retrying
/// the removal needs is kept: its server, its user ID and its device_key.
struct PendingRemoval: Codable, Equatable {
  let host: String
  let userID: String
  let deviceKey: String
}

protocol PendingRemovalStore {
  func load() throws -> [PendingRemoval]
  func save(_ removals: [PendingRemoval]) throws
}

struct KeychainPendingRemovalStore: PendingRemovalStore {
  var service = "app.frict.ios.accounts"

  func load() throws -> [PendingRemoval] {
    try KeychainJSON(service: service, item: "pending-removals").load()
  }
  func save(_ removals: [PendingRemoval]) throws {
    try KeychainJSON(service: service, item: "pending-removals").save(removals)
  }
}

/// Removes `account` from this phone without its server: the pending removal is saved first,
/// then the account, then its approval_key is deleted. The device_key stays until the server
/// confirms. Changes nothing if either save fails.
func removeHere(
  _ account: Account, store: any AccountStore, pending: any PendingRemovalStore,
  deleteKey: (String) -> Void
) -> Bool {
  let removal = PendingRemoval(
    host: account.host, userID: account.userID, deviceKey: account.keys.device)
  let before: [PendingRemoval]
  do {
    before = try pending.load()
    try pending.save(before.contains(removal) ? before : before + [removal])
  } catch {
    return false
  }
  do {
    try store.save(try store.load().filter { $0.keys != account.keys })
  } catch {
    try? pending.save(before)
    return false
  }
  deleteKey(account.keys.approval)
  return true
}

/// Tells `removal`'s server again. Once it confirms (`200`, or `404`: already gone), or the
/// device_key is gone so it never can, the pending removal is dropped, then its device_key
/// deleted. Returns whether the removal is done.
@MainActor
func retryRemoval(
  _ removal: PendingRemoval, tellServer: () async -> ServerRemoval,
  pending: any PendingRemovalStore, holds: (String) -> Bool, deleteKey: (String) -> Void
) async -> Bool {
  if holds(removal.deviceKey) {
    switch await tellServer() {
    case .removed, .alreadyGone: break
    case .notTold, .updateRequired: return false
    }
  }
  do {
    try pending.save(try pending.load().filter { $0 != removal })
  } catch {
    return false
  }
  deleteKey(removal.deviceKey)
  return true
}
