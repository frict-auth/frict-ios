import FirebaseCore
import FirebaseMessaging
import UIKit
import UserNotifications

/// FCM through the Firebase Installation ID (FID), configured from the bundle's
/// GoogleService-Info.plist. Without one the app gets no pushes and finds requests by polling.
@MainActor
final class FirebasePushRegistrar: NSObject, PushRegistrar, MessagingDelegate {
  private var onFID: (@MainActor (String) -> Void)?
  private var configured = false

  func register(onFID: @escaping @MainActor (String) -> Void) {
    self.onFID = onFID
    guard configure() else { return }
    Task {
      await requestNotificationPermission()
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  func apnsToken(_ token: Data) {
    guard configured else { return }
    Messaging.messaging().apnsToken = token
    Messaging.messaging().register { @Sendable error in
      if let error {
        pushLog.error("FCM registration failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  func unregister() {
    guard configured else { return }
    Messaging.messaging().unregister { @Sendable error in
      if let error {
        pushLog.error("FCM unregistration failed: \(String(describing: error), privacy: .public)")
      }
    }
  }

  nonisolated func messaging(_ messaging: Messaging, didReceiveRegistration installationId: String?)
  {
    guard let fid = installationId else { return }
    Task { @MainActor in self.onFID?(fid) }
  }

  private func configure() -> Bool {
    if configured { return true }
    guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil else {
      pushLog.notice("no GoogleService-Info.plist: no pushes, polling only")
      return false
    }
    FirebaseApp.configure()
    Messaging.messaging().delegate = self
    configured = true
    return true
  }
}

func requestNotificationPermission() async {
  do {
    _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
  } catch {
    pushLog.error("notification permission: \(String(describing: error), privacy: .public)")
  }
}

#if DEBUG && targetEnvironment(simulator)
  /// The simulator gets no FCM registration. With FRICT_E2E_FID set, Debug simulator builds
  /// report that FID instead, after asking to notify, so the e2e can push with simctl.
  @MainActor func platformRegistrar() -> any PushRegistrar {
    if let fid = ProcessInfo.processInfo.environment["FRICT_E2E_FID"] {
      return FixedFIDRegistrar(fid: fid)
    }
    return FirebasePushRegistrar()
  }

  @MainActor
  final class FixedFIDRegistrar: PushRegistrar {
    let fid: String

    init(fid: String) { self.fid = fid }

    func register(onFID: @escaping @MainActor (String) -> Void) {
      Task {
        await requestNotificationPermission()
        onFID(fid)
      }
    }

    func apnsToken(_ token: Data) {}
    func unregister() {}
  }
#else
  @MainActor func platformRegistrar() -> any PushRegistrar { FirebasePushRegistrar() }
#endif
