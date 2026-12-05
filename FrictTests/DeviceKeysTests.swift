import CryptoKit
import Security
import XCTest

@testable import Frict

final class KeySpecTests: XCTestCase {
  func testDeviceKeyNeverAsksForTheUser() {
    for mode in UnlockMode.allCases {
      XCTAssertEqual(
        keySpec(.device, mode),
        KeySpec(
          flags: [.privateKeyUsage],
          accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    }
  }

  func testBiometryOrPasscodeApprovalKeyNeedsUserPresence() {
    XCTAssertEqual(
      keySpec(.approval, .biometryOrPasscode),
      KeySpec(
        flags: [.privateKeyUsage, .userPresence],
        accessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String))
  }

  func testBiometryOnlyApprovalKeyNeedsTheCurrentBiometrySet() {
    XCTAssertEqual(
      keySpec(.approval, .biometryOnly),
      KeySpec(
        flags: [.privateKeyUsage, .biometryCurrentSet],
        accessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String))
  }

  func testDefaultModeIsBiometryOrPasscode() {
    XCTAssertEqual(UnlockMode.allCases.first, .biometryOrPasscode)
  }

  func testSPKIHeaderMatchesCryptoKit() {
    let key = P256.Signing.PrivateKey()
    XCTAssertEqual(
      p256SPKIHeader + key.publicKey.x963Representation, key.publicKey.derRepresentation)
  }
}

/// Keys from the build's own KeyMaker, in the keychain: on a debug simulator build that is
/// the software keychain, on a device the Secure Enclave.
final class StoredKeyTests: XCTestCase {
  func testRequestSignedWithTheStoredDeviceKeyVerifies() throws {
    let maker = platformKeyMaker()
    let tags = KeyTags.random()
    let keys = try maker.create(tags, mode: .biometryOrPasscode)
    defer { maker.delete(tags) }

    let body = Data(#"{"fid":"x"}"#.utf8)
    let header = try authorization(
      signer: storedSigner(tags.device), userID: userID, unixSeconds: 1_762_345_678,
      path: "/device/v1/fid", body: body)

    let prefix = "Frict-P256 \(userID):1762345678:"
    XCTAssertTrue(header.hasPrefix(prefix))
    let signature = try P256.Signing.ECDSASignature(
      derRepresentation: base64URLDecoded(String(header.dropFirst(prefix.count))))
    let publicKey = try P256.Signing.PublicKey(derRepresentation: keys.deviceKey)
    XCTAssertTrue(
      publicKey.isValidSignature(
        signature,
        for: signedBytes(
          userID: userID, unixSeconds: 1_762_345_678, path: "/device/v1/fid", body: body)))
    XCTAssertNotEqual(keys.deviceKey, keys.approvalKey)
  }

  func testDeletedKeysAreGone() throws {
    let maker = platformKeyMaker()
    let tags = KeyTags.random()
    _ = try maker.create(tags, mode: .biometryOrPasscode)
    maker.delete(tags)
    XCTAssertThrowsError(try storedSigner(tags.device))
    XCTAssertThrowsError(try storedSigner(tags.approval))
  }
}

final class ReleaseBuildTests: XCTestCase {
  /// CI runs this with `-configuration Release`; a debug build skips it.
  @MainActor
  func testReleaseBuildUsesSecureEnclaveAndAppAttest() throws {
    #if DEBUG
      throw XCTSkip("debug build: the Release unit step runs this")
    #else
      XCTAssertTrue(
        platformKeyMaker() is SecureEnclaveKeyMaker,
        "a release build must make keys in the Secure Enclave, got \(type(of: platformKeyMaker()))")
      XCTAssertTrue(
        platformAttester() is DeviceCheckAttester,
        "a release build must use App Attest, got \(type(of: platformAttester()))")
      XCTAssertTrue(
        platformUnlocker() is LocalAuthenticationUnlocker,
        "a release build must unlock with LocalAuthentication, got \(type(of: platformUnlocker()))")
    #endif
  }
}

final class KeychainAccountStoreTests: XCTestCase {
  let store = KeychainAccountStore(service: "app.frict.ios.tests.\(UUID().uuidString)")

  override func tearDown() {
    SecItemDelete(
      [kSecClass: kSecClassGenericPassword, kSecAttrService: store.service] as CFDictionary)
  }

  func testSavesAndLoadsAccountsOnThisDeviceOnly() throws {
    XCTAssertEqual(try store.load(), [])
    try store.save([account(0)])
    try store.save([account(0), account(1)])
    XCTAssertEqual(try store.load(), [account(0), account(1)])

    var item: CFTypeRef?
    XCTAssertEqual(
      SecItemCopyMatching(
        [
          kSecClass: kSecClassGenericPassword, kSecAttrService: store.service,
          kSecReturnAttributes: true,
        ] as CFDictionary, &item), errSecSuccess)
    let attributes = try XCTUnwrap(item as? [String: Any])
    XCTAssertEqual(
      attributes[kSecAttrAccessible as String] as? String,
      kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    XCTAssertNotEqual(attributes[kSecAttrSynchronizable as String] as? Bool, true)
  }
}
