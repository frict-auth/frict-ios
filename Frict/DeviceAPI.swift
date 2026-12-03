import Foundation

/// Every request carries the app's build number (CFBundleVersion), outside the signed bytes.
let appVersionHeader = "Frict-App-Version"

enum DeviceResponse: Equatable {
  case ok(status: Int, body: Data)
  /// HTTP 426 `app_update_required`: the server refuses this app version.
  case updateRequired
  case networkError(String)
}

/// frict-server's device API.
@MainActor
protocol DeviceAPI {
  func post(host: String, path: String, body: Data, authorization: String) async -> DeviceResponse
}

/// The device API at `https://<host>`.
struct HTTPSDeviceAPI: DeviceAPI {
  var session = URLSession.shared
  var appVersion = bundleAppVersion()

  func post(host: String, path: String, body: Data, authorization: String) async
    -> DeviceResponse
  {
    guard let url = URL(string: "https://\(host)\(path)") else {
      return .networkError("bad host \(host)")
    }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    request.setValue(appVersion, forHTTPHeaderField: appVersionHeader)
    request.httpBody = body
    do {
      let (data, response) = try await session.data(for: request)
      return deviceResponse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
    } catch {
      return .networkError(error.localizedDescription)
    }
  }
}

func deviceResponse(status: Int, body: Data) -> DeviceResponse {
  let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"]
  if status == 426, error as? String == "app_update_required" {
    return .updateRequired
  }
  return .ok(status: status, body: body)
}

func bundleAppVersion(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
  info["CFBundleVersion"] as? String ?? "0"
}
