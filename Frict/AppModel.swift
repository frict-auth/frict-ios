import AVFoundation
import Foundation
import Observation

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
  var link = ""
  var mode = UnlockMode.biometryOrPasscode
  var busy = false
  var message: String?
  var label = ""

  private let store: any AccountStore
  private let enroller: Enroller

  init(store: any AccountStore = KeychainAccountStore(), api: any DeviceAPI = HTTPSDeviceAPI()) {
    self.store = store
    enroller = Enroller(
      keys: platformKeyMaker(), attester: platformAttester(), store: store, api: api)
    accounts = (try? store.load()) ?? []
    screen = accounts.isEmpty ? .enroll : .accounts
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
