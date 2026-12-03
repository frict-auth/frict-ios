import XCTest

@testable import Frict

final class StubProtocol: URLProtocol {
  nonisolated(unsafe) static var requests: [URLRequest] = []
  nonisolated(unsafe) static var reply = (status: 200, body: Data())

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.requests.append(request)
    let response = HTTPURLResponse(
      url: request.url!, statusCode: Self.reply.status, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Self.reply.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@MainActor
final class HTTPSDeviceAPITests: XCTestCase {
  func api() -> HTTPSDeviceAPI {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubProtocol.self]
    return HTTPSDeviceAPI(session: URLSession(configuration: config), appVersion: "7")
  }

  func testPostCarriesAuthorizationAndAppVersionOverHTTPS() async throws {
    StubProtocol.requests = []
    StubProtocol.reply = (200, Data(#"{"username":"alice"}"#.utf8))

    let response = await api().post(
      host: "api.example.org:8443", path: "/device/v1/enroll", body: Data("{}".utf8),
      authorization: "Frict-P256 x")

    XCTAssertEqual(response, .ok(status: 200, body: Data(#"{"username":"alice"}"#.utf8)))
    let request = try XCTUnwrap(StubProtocol.requests.first)
    XCTAssertEqual(request.url?.absoluteString, "https://api.example.org:8443/device/v1/enroll")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Frict-App-Version"), "7")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Frict-P256 x")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
  }

  func testUpdateRequiredFromTheServer() async {
    StubProtocol.reply = (426, Data(#"{"error":"app_update_required","min_version":9}"#.utf8))
    let response = await api().post(
      host: "h.example", path: "/device/v1/enroll", body: Data(), authorization: "")
    XCTAssertEqual(response, .updateRequired)
  }
}
