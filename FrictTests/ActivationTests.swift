import XCTest

@testable import Frict

final class ActivationTests: XCTestCase {
  func testAcceptsTheLinkFrictServerIssues() {
    XCTAssertEqual(
      parseActivation(activationLink(host: "api.example.org:8443")),
      Activation(host: "api.example.org:8443", userID: userID, code: "CODE1234"))
  }

  func testTrimsWhitespaceAndDecodesTheQuery() {
    XCTAssertEqual(
      parseActivation("  frict://enroll?user_id=\(userID)&code=A%2BB&host=h.example\n")?.code,
      "A+B")
  }

  func testRejectsAnyOtherScheme() {
    for scheme in ["https", "http", "FRICT", "frict2", "javascript"] {
      XCTAssertNil(
        parseActivation(activationLink().replacingOccurrences(of: "frict:", with: "\(scheme):")),
        scheme)
    }
  }

  func testRejectsAnyOtherHost() {
    XCTAssertNil(
      parseActivation(activationLink().replacingOccurrences(of: "//enroll", with: "//remove")))
    XCTAssertNil(
      parseActivation(activationLink().replacingOccurrences(of: "//enroll", with: "///")))
  }

  func testRejectsMissingOrEmptyFields() {
    XCTAssertNil(parseActivation("frict://enroll?host=h.example&user_id=\(userID)"))
    XCTAssertNil(parseActivation("frict://enroll?code=C&user_id=\(userID)"))
    XCTAssertNil(parseActivation("frict://enroll?code=C&host=h.example"))
    XCTAssertNil(parseActivation(activationLink(code: "")))
    XCTAssertNil(parseActivation("frict://enroll"))
    XCTAssertNil(parseActivation(""))
  }

  func testRejectsMalformedUserID() {
    for id in [
      "DUabcdefghijklmnopqrstuvwxyz", "DU" + String(repeating: "A", count: 25),
      "XX" + String(repeating: "A", count: 26), "DU" + String(repeating: "1", count: 26),
    ] {
      XCTAssertNil(parseActivation(activationLink(userID: id)), id)
    }
  }

  func testRejectsHostsThatAreNotAHostAndPort() {
    for host in [
      "evil.example/path", "a@b.example", "h.example:123456", "h.example:", "", "h example",
    ] {
      XCTAssertNil(parseActivation(activationLink(host: host)), host)
    }
  }
}
