import SwiftUI

@main
struct FrictApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
      ContentView(model: model)
        .onOpenURL { model.open($0) }
    }
  }
}
