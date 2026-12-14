import AVFoundation
import Foundation
import Observation
import os

/// What the app shows for one account besides the account itself.
struct AccountState: Equatable {
  var challenge: Challenge?
  var status: String?
  var pollError: String?
  /// Set once the keychain lost one of the account's keys: the only way on is removing it.
  var keyLost: LostKey?
  /// The account's server answered a request with 426.
  var updateRequired = false
}

/// An account its server could not be told to remove, and why.
struct NotTold: Equatable {
  let account: Account
  let reason: String
}

@MainActor
@Observable
final class AppModel {
  enum Screen: Equatable {
    case accounts
    case enroll
    case scanning
    case name(Account)
  }

  var screen = Screen.enroll
  var accounts: [Account] = []
  var states: [KeyTags: AccountState] = [:]
  var link = ""
  var mode = UnlockMode.biometryOrPasscode
  var busy = false
  var message: String?
  var label = ""
  var confirmingRemove: Account?
  var serverNotTold: NotTold?
  var explainingKeyLoss: Account?
  var showingAbout = false
  /// Set once an account enrolled from a link another app opened is added, until the app
  /// leaves the screen or another enrollment starts.
  var returnHint = false

  private let store: any AccountStore
  private let pending: any PendingRemovalStore
  private let registrar: any PushRegistrar
  private let api: any DeviceAPI
  private let keys: any KeyMaker
  private let unlocker: any ApprovalUnlocker
  private let deviceSigner: (KeyTags) throws -> Signer
  private let holds: (String) -> Bool
  private let deleteKey: (String) -> Void
  private let unixSeconds: () -> Int64
  private let enroller: Enroller
  private var pollTasks: [KeyTags: Task<Void, Never>] = [:]
  private var pushRegistered = false
  private var openedLink: String?
  /// This app's FID, once registered for pushes.
  private(set) var fid: String?

  init(
    store: any AccountStore = KeychainAccountStore(),
    pending: any PendingRemovalStore = KeychainPendingRemovalStore(),
    registrar: any PushRegistrar, api: any DeviceAPI = HTTPSDeviceAPI(),
    keys: any KeyMaker = platformKeyMaker(), attester: any AppAttester = platformAttester(),
    unlocker: any ApprovalUnlocker = platformUnlocker(),
    deviceSigner: @escaping (KeyTags) throws -> Signer = keychainDeviceSigner,
    holds: @escaping (String) -> Bool = keychainHolds,
    deleteKey: @escaping (String) -> Void = Frict.deleteKey,
    unixSeconds: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.store = store
    self.pending = pending
    self.registrar = registrar
    self.api = api
    self.keys = keys
    self.unlocker = unlocker
    self.deviceSigner = deviceSigner
    self.holds = holds
    self.deleteKey = deleteKey
    self.unixSeconds = unixSeconds
    enroller = Enroller(
      keys: keys, attester: attester, store: store, api: api, unixSeconds: unixSeconds)
    accounts = (try? store.load()) ?? []
    screen = accounts.isEmpty ? .enroll : .accounts
  }

  func state(_ account: Account) -> AccountState { states[account.keys] ?? AccountState() }

  var updateRequired: Bool { states.values.contains { $0.updateRequired } }

  /// The app left the screen.
  func background() {
    stopPolling()
    returnHint = false
  }

  /// The app came to the screen: check every account's keys, poll each, register for pushes
  /// and retry pending removals.
  func foreground() {
    for account in accounts {
      if let lost = lostKey(account.keys, holds: holds) { lose(account, lost) }
    }
    startPolling()
    registerForPush()
    Task { await retryPendingRemovals() }
  }

  /// Once per launch with an account: each FID reported goes to every account's server.
  private func registerForPush() {
    guard !pushRegistered, !accounts.isEmpty else { return }
    pushRegistered = true
    registrar.register { [weak self] fid in Task { await self?.registered(fid) } }
  }

  /// Sends a new FID to every account's server, each at once.
  func registered(_ fid: String) async {
    self.fid = fid
    await withTaskGroup(of: Void.self) { group in
      for account in accounts { group.addTask { await self.sendFID(fid, to: account) } }
    }
  }

  private func sendFID(_ fid: String, to account: Account) async {
    switch await approvals(account).sendFID(fid) {
    case .sent: pushLog.notice("FID sent")
    case .updateRequired: update(account) { $0.updateRequired = true }
    case .failed(let reason): pushLog.error("FID not sent: \(reason, privacy: .public)")
    }
  }

  /// Tells each pending removal's server again.
  func retryPendingRemovals() async {
    for removal in (try? pending.load()) ?? [] { await retry(removal) }
  }

  private func retry(_ removal: PendingRemoval) async {
    let client = Approvals(
      host: removal.host, userID: removal.userID, api: api,
      deviceSigner: { [deviceSigner] in
        try deviceSigner(KeyTags(device: removal.deviceKey, approval: ""))
      }, unixSeconds: unixSeconds)
    _ = await retryRemoval(
      removal, tellServer: { await client.remove() }, pending: pending, holds: holds,
      deleteKey: deleteKey)
  }

  /// A push notification was tapped. Only its user ID is used: the one account with it shows
  /// its request as its own server returns it; for a pending removal the app says the account
  /// was removed and retries; anything else does nothing.
  func openPush(userID: String?) async {
    switch pushTarget(userID: userID, accounts: accounts, pending: (try? pending.load()) ?? []) {
    case .account(let account):
      if screen == .enroll || screen == .scanning { screen = .accounts }
      guard state(account).challenge == nil, state(account).keyLost == nil else { return }
      let poll = await approvals(account).poll(shownID: nil)
      apply(account, poll.update)
    case .removed(let removal):
      message = removedMessage
      await retry(removal)
    case .nothing:
      pushLog.notice("push for no single account: ignored")
    }
  }

  /// A push arrived while the app is open.
  func pushArrived(userID: String?) async {
    if case .removed(let removal) = pushTarget(
      userID: userID, accounts: accounts, pending: (try? pending.load()) ?? [])
    {
      await retry(removal)
    }
  }

  /// Polls every account that has no poll running, each on its own task, so a slow or dead
  /// server delays only its own account.
  func startPolling() {
    for account in accounts where pollTasks[account.keys] == nil {
      pollTasks[account.keys] = Task { await self.poll(account.keys) }
    }
  }

  func stopPolling() {
    for task in pollTasks.values { task.cancel() }
    pollTasks = [:]
  }

  private func poll(_ keys: KeyTags) async {
    while !Task.isCancelled, let account = accounts.first(where: { $0.keys == keys }) {
      let poll = await approvals(account).poll(shownID: state(account).challenge?.id)
      if Task.isCancelled { return }
      apply(account, poll.update)
      try? await Task.sleep(for: .seconds(poll.nextSeconds))
    }
    if !Task.isCancelled { pollTasks[keys] = nil }
  }

  /// The account whose answer is in flight.
  private var answering: KeyTags?

  func apply(_ account: Account, _ update: PollUpdate) {
    guard accounts.contains(where: { $0.keys == account.keys }) else { return }
    var s = state(account)
    if case .failed(let message) = update {
      s.pollError = message
    } else {
      s.pollError = nil
      if update != .updateRequired { s.updateRequired = false }
    }
    switch update {
    case .show(let challenge):
      if s.challenge == nil && s.keyLost == nil {
        s.challenge = challenge
        s.status = nil
      }
    case .withdrawn(let id):
      if s.challenge?.id == id && answering != account.keys {
        s.challenge = nil
        s.status = "The sign-in request is no longer pending."
      }
    case .keyLost(let key):
      s.keyLost = max(key, s.keyLost ?? key)
      s.challenge = nil
    case .updateRequired: s.updateRequired = true
    case .noChange, .failed: break
    }
    states[account.keys] = s
  }

  private func lose(_ account: Account, _ key: LostKey) { apply(account, .keyLost(key)) }

  private func update(_ account: Account, _ change: (inout AccountState) -> Void) {
    var s = state(account)
    change(&s)
    states[account.keys] = s
  }

  /// Unlocks the account's approval_key as its unlock mode allows, then sends `answer` to the
  /// challenge on screen signed with it.
  func answer(_ account: Account, _ answer: Answer) async {
    guard let challenge = state(account).challenge, !busy else { return }
    busy = true
    answering = account.keys
    defer {
      busy = false
      answering = nil
    }
    update(account) { $0.status = nil }
    let signer: Signer
    do {
      signer = try await unlocker.unlock(account, reason: unlockReason(answer, account))
    } catch let lost as KeyLost {
      lose(account, lost.key)
      return
    } catch UnlockError.cancelled {
      return
    } catch {
      update(account) { $0.status = "Cannot use the approval key: \(error)" }
      return
    }
    let result = await approvals(account).answer(challenge.id, answer, approvalSigner: signer)
    update(account) { s in
      switch result {
      case .answered(let answer):
        s.challenge = nil
        s.status = answered(answer)
      case .notPending:
        s.challenge = nil
        s.status = "The server says this sign-in request was already answered or has expired."
      case .notFound:
        s.challenge = nil
        s.status = "The server does not know this sign-in request."
      case .rejected(let status, let error):
        s.status = "The server refused the answer (HTTP \(status) \(error))."
      case .networkError(let reason): s.status = "Could not reach the server: \(reason)"
      case .notSigned(let reason): s.status = "Cannot use the approval key: \(reason)"
      case .updateRequired: s.updateRequired = true
      }
    }
  }

  /// Tells the account's server first; only once it no longer holds the enrollment is the
  /// account deleted here, then its keys.
  func remove(_ account: Account) async {
    confirmingRemove = nil
    busy = true
    defer { busy = false }
    message = nil
    let result = await removeAccount(
      account, tellServer: { await self.approvals(account).remove() }, store: store,
      deleteKeys: { [keys] in keys.delete($0) })
    switch result {
    case .removed: removed(account)
    case .notRemovedHere:
      update(account) {
        $0.status =
          "Removed on the server, but could not remove the account from this phone. "
          + "Try again."
      }
    case .serverNotTold(let reason): serverNotTold = NotTold(account: account, reason: reason)
    case .updateRequired: update(account) { $0.updateRequired = true }
    }
  }

  /// Deletes the account from this phone; its server is told again later.
  func removeAnyway(_ account: Account) {
    serverNotTold = nil
    if removeHere(account, store: store, pending: pending, deleteKey: deleteKey) {
      removed(account)
    } else {
      update(account) { $0.status = "Could not remove the account from this phone." }
    }
  }

  private func removed(_ account: Account) {
    accounts = (try? store.load()) ?? accounts.filter { $0.keys != account.keys }
    states[account.keys] = nil
    pollTasks.removeValue(forKey: account.keys)?.cancel()
    message = "Removed \(account.label)."
    if accounts.isEmpty {
      screen = .enroll
      registrar.unregister()
      pushRegistered = false
      fid = nil
    }
  }

  private func approvals(_ account: Account) -> Approvals {
    Approvals(
      account: account, api: api,
      deviceSigner: { [deviceSigner] in try deviceSigner(account.keys) },
      unixSeconds: unixSeconds)
  }

  /// A link opened from outside the app fills the enrollment form; nothing else is done
  /// with it.
  func open(_ url: URL) {
    link = url.absoluteString
    openedLink = link
    message = nil
    if case .name = screen { return }
    screen = .enroll
  }

  func enroll() async {
    busy = true
    defer { busy = false }
    returnHint = false
    let fromOpenedLink = link == openedLink
    let result = await enroller.enroll(link, mode: mode)
    if case .enrolled(let account) = result {
      openedLink = nil
      returnHint = fromOpenedLink
      accounts = (try? store.load()) ?? accounts + [account]
      if let fid { await sendFID(fid, to: account) }
      registerForPush()
      link = ""
      label = account.label
      message = nil
      screen = .name(account)
    } else {
      message = describe(result)
    }
  }

  func saveName(_ account: Account) {
    do {
      _ = try nameAccount(account, edited: label, store: store)
      accounts = try store.load()
      screen = .accounts
      startPolling()
    } catch {
      message = "Couldn't save the name: \(error)"
    }
  }

  /// Asks for the camera only now, when the person chose to scan.
  func scan() async {
    message = nil
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      screen = .scanning
    case .notDetermined:
      if await AVCaptureDevice.requestAccess(for: .video) {
        screen = .scanning
      } else {
        message = cameraRefused
      }
    default:
      message = cameraRefused
    }
  }

  /// A scanned code that is not an activation link is shown as rejected and never opened.
  func scanned(_ code: String) -> Bool {
    guard parseActivation(code) != nil else {
      message = "Not a Frict activation code."
      return false
    }
    link = code
    openedLink = nil
    message = nil
    screen = .enroll
    return true
  }

  private let cameraRefused = "Camera access is off. Paste or open the activation link instead."
}

let removedMessage = "This account was removed."
let returnHintText =
  "Account added. To finish signing in, tap the back arrow at the top left to return to your "
  + "browser, or switch back to it."
let pushLog = Logger(subsystem: "app.frict.ios", category: "push")

/// What the unlock prompt says: the answer and the account it is for.
func unlockReason(_ answer: Answer, _ account: Account) -> String {
  switch answer {
  case .approve: "Approve this sign-in for \(account.label)"
  case .deny: "Deny this sign-in for \(account.label)"
  case .notMe: "Report this sign-in for \(account.label) as not you"
  }
}

func answered(_ answer: Answer) -> String {
  switch answer {
  case .approve: "Approved."
  case .deny: "Denied."
  case .notMe: "Denied and reported as not you."
  }
}

func keyLostExplanation(_ key: LostKey, _ mode: UnlockMode) -> String {
  switch (key, mode) {
  case (.deviceKey, _):
    "Its device key is gone from this phone, so it can't check for sign-in requests or sign "
      + "anything. Remove the account, then enroll again."
  case (.approvalKey, .biometryOnly):
    "iOS invalidated its approval key. With Face ID or Touch ID only, that happens when Face "
      + "ID or a fingerprint is added or removed, or the passcode is turned off. Remove the "
      + "account, then enroll again."
  case (.approvalKey, .biometryOrPasscode):
    "iOS deleted its approval key. With Face ID, Touch ID or passcode, that happens when the "
      + "passcode is turned off. Remove the account, then enroll again."
  }
}

func describe(_ result: EnrollResult) -> String {
  switch result {
  case .enrolled(let account): "Enrolled \(account.label)."
  case .notAnActivationLink: "That is not a Frict activation link."
  case .alreadyEnrolled: "This account is already on this phone."
  case .tooManyAccounts: "This phone already holds \(maxAccounts) accounts. Remove one first."
  case .keysUnavailable(let reason):
    "Couldn't create keys. A passcode is required, and Face ID or Touch ID for that unlock "
      + "mode. (\(reason))"
  case .attestationFailed(let reason):
    "This iPhone couldn't prove to the server that it runs the genuine Frict app. (\(reason))"
  case .rejected(status: 401):
    "The server refused this phone. The code may have expired or already been used, or the "
      + "server may not accept this app. Ask the server's administrator, or start enrollment "
      + "again for a new code."
  case .rejected(let status): "The server refused the enrollment (HTTP \(status))."
  case .updateRequired: "Update Frict: this server needs a newer version of the app."
  case .networkError(let reason): "Couldn't reach the server: \(reason)"
  case .storageFailed(let reason): "Couldn't save the account: \(reason)"
  }
}
