import SwiftUI

@main
struct FrictApp: App {
  @State private var model = AppModel()
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      ContentView(model: model)
        .onOpenURL { model.open($0) }
    }
    .onChange(of: scenePhase, initial: true) {
      if scenePhase == .active {
        model.foreground()
      } else if scenePhase == .background {
        model.stopPolling()
      }
    }
  }
}
