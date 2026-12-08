import SwiftUI
import UIKit
import UserNotifications

@main
struct FrictApp: App {
  @UIApplicationDelegateAdaptor private var delegate: AppDelegate
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      ContentView(model: delegate.model)
        .onOpenURL { delegate.model.open($0) }
    }
    .onChange(of: scenePhase, initial: true) {
      if scenePhase == .active {
        delegate.model.foreground()
      } else if scenePhase == .background {
        delegate.model.stopPolling()
      }
    }
  }
}

/// Owns the model, so pushes and their taps reach it from launch on.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  let registrar: any PushRegistrar
  let model: AppModel

  override init() {
    registrar = platformRegistrar()
    model = AppModel(registrar: registrar)
    super.init()
  }

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
  ) {
    registrar.apnsToken(token)
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
    pushLog.error("APNs registration failed: \(String(describing: error), privacy: .public)")
  }

  /// A push while the app is open is shown as usual. UIKit wants both handlers called on the
  /// main thread.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping @Sendable (
        UNNotificationPresentationOptions
      ) -> Void
  ) {
    let userID = pushUserID(notification.request.content.userInfo)
    Task { @MainActor in
      completionHandler([.banner, .list, .sound])
      await model.pushArrived(userID: userID)
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping @Sendable () -> Void
  ) {
    let userID = pushUserID(response.notification.request.content.userInfo)
    Task { @MainActor in
      await model.openPush(userID: userID)
      completionHandler()
    }
  }
}
