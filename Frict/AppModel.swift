import AVFoundation
import Foundation
import Observation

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

  private let store: any AccountStore
  private let api: any DeviceAPI
  private let keys: any KeyMaker
  private let unlocker: any ApprovalUnlocker
  private let deviceSigner: (KeyTags) throws -> Signer
  private let holds: (String) -> Bool
  private let unixSeconds: () -> Int64
  private let enroller: Enroller
  private var pollTasks: [KeyTags: Task<Void, Never>] = [:]

  init(
    store: any AccountStore = KeychainAccountStore(), api: any DeviceAPI = HTTPSDeviceAPI(),
    keys: any KeyMaker = platformKeyMaker(), attester: any AppAttester = platformAttester(),
    unlocker: any ApprovalUnlocker = platformUnlocker(),
    deviceSigner: @escaping (KeyTags) throws -> Signer = keychainDeviceSigner,
    holds: @escaping (String) -> Bool = keychainHolds,
    unixSeconds: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }
  ) {
    self.store = store
    self.api = api
    self.keys = keys
    self.unlocker = unlocker
    self.deviceSigner = deviceSigner
    self.holds = holds
    self.unixSeconds = unixSeconds
    enroller = Enroller(
      keys: keys, attester: attester, store: store, api: api, unixSeconds: unixSeconds)
    accounts = (try? store.load()) ?? []
    screen = accounts.isEmpty ? .enroll : .accounts
  }

  func state(_ account: Account) -> AccountState { states[account.keys] ?? AccountState() }

  var updateRequired: Bool { states.values.contains { $0.updateRequired } }

  /// The app came to the screen: check every account's keys and poll each.
  func foreground() {
    for account in accounts {
      if let lost = lostKey(account.keys, holds: holds) { lose(account, lost) }
    }
    startPolling()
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
    let result = await approvals(account).answer(
      challenge.id, answer, approvalSigner: (try? deviceSigner(account.keys)) ?? signer)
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

  /// Deletes the account from this phone only; its server keeps the enrollment.
  func removeAnyway(_ account: Account) {
    serverNotTold = nil
    if unenroll(account, store: store, deleteKeys: { [keys] in keys.delete($0) }) {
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
    if accounts.isEmpty { screen = .enroll }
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
    message = nil
    if case .name = screen { return }
    screen = .enroll
  }

  func enroll() async {
    busy = true
    defer { busy = false }
    let result = await enroller.enroll(link, mode: mode)
    if case .enrolled(let account) = result {
      accounts = (try? store.load()) ?? accounts + [account]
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
    message = nil
    screen = .enroll
    return true
  }

  private let cameraRefused = "Camera access is off. Paste or open the activation link instead."
}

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
  case .rejected(let status): "The server refused the enrollment (HTTP \(status))."
  case .updateRequired: "Update Frict: this server needs a newer version of the app."
  case .networkError(let reason): "Couldn't reach the server: \(reason)"
  case .storageFailed(let reason): "Couldn't save the account: \(reason)"
  }
}
