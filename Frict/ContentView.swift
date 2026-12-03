import SwiftUI

struct ContentView: View {
  var body: some View {
    VStack(spacing: 8) {
      Text("Frict").font(.largeTitle)
      Text(versionLine()).font(.footnote).foregroundStyle(.secondary)
    }
    .padding()
  }
}

func versionLine(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
  let version = info["CFBundleShortVersionString"] as? String ?? "?"
  let build = info["CFBundleVersion"] as? String ?? "?"
  return "Version \(version) (\(build))"
}
