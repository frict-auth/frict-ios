import Foundation

let fidPath = "/device/v1/fid"

/// The user ID a push names. Nothing else in a push is used.
func pushUserID(_ userInfo: [AnyHashable: Any]) -> String? {
  userInfo["user_id"] as? String
}

enum PushTarget: Equatable {
  /// The one account with the push's user ID.
  case account(Account)
  /// An account removed here whose server has not confirmed it.
  case removed(PendingRemoval)
  /// Unknown, or more than one account has it.
  case nothing
}

func pushTarget(userID: String?, accounts: [Account], pending: [PendingRemoval]) -> PushTarget {
  guard let userID else { return .nothing }
  let matches = accounts.filter { $0.userID == userID }
  if matches.count == 1 { return .account(matches[0]) }
  if matches.isEmpty, let removal = pending.first(where: { $0.userID == userID }) {
    return .removed(removal)
  }
  return .nothing
}

/// Registers this app for pushes and reports its Firebase Installation ID (FID).
@MainActor
protocol PushRegistrar: AnyObject {
  /// Asks for permission to notify, then registers; `onFID` gets the FID once registered and
  /// again whenever it changes.
  func register(onFID: @escaping @MainActor (String) -> Void)
  /// The APNs device token, from the app delegate.
  func apnsToken(_ token: Data)
  /// Stops pushes to this app.
  func unregister()
}

enum FIDUpdate: Equatable {
  case sent
  case updateRequired
  case failed(String)
}
