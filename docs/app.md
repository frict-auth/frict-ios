# App behaviour

How the iOS app behaves, with the reason for a choice where it has one.
[frict-android's app.md](https://github.com/frict-auth/frict-android/blob/main/docs/app.md)
is the reference; this page says where iOS differs.

## Accounts and labels

- The app holds up to 10 accounts (`maxAccounts`); an 11th is refused before
  keys are created or a request is sent, so the refusal leaves no keys behind
  and the activation code unspent.
- A link for a user already on this phone (same host and user ID) is refused.
- Each account has its own host, user ID, unlock mode, label, and
  `device_key` and `approval_key` under their own keychain application tags.
- Accounts are one keychain item, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
  and not synchronizable: never in iCloud Keychain, never restored to another
  phone.
- The label is suggested after enrollment as `<username> @ <hostname>`
  (username from the server's enroll reply, hostname from the link) and can
  be edited. Empty means the suggestion; it is trimmed and cut to 64
  characters, and never leaves the phone. With no username from the server,
  an account is named `<hostname> · <first 8 characters of user ID>`.

## Enrollment

- The input is an activation link, `frict://enroll?code=…&host=…&user_id=…`,
  pasted, opened (the app registers the `frict` scheme; opening a link only
  fills the form) or scanned.
- A link is accepted only with scheme `frict`, host `enroll`, a `host` of
  letters, digits, dots and hyphens with an optional port, a `user_id` of `DU`
  and 26 base32 characters, and a non-empty `code`. Anything else is refused
  and never opened.
- "Scan QR code" asks for the camera when tapped; if refused, the screen says
  to paste or open the link instead. The scanner reads QR codes only
  (AVFoundation `AVCaptureMetadataOutput`) and accepts only a code that passes
  the same check; anything else is shown as rejected. It stops at the first
  activation link. Frames stay on the phone.
- Enrolling creates both keys, proves them with App Attest (below) and sends
  the enroll request signed with `device_key`, with fid `no-fid` (no push
  yet). The account is saved once the server accepts; otherwise the new keys
  are deleted.
- Every request sends `Frict-App-Version: <CFBundleVersion>`. HTTP 426
  `app_update_required` shows "Update Frict" and does nothing else.

### Attestation

App Attest can't attest Secure Enclave keys, only its own. Each enrollment
makes a new App Attest key (`DCAppAttestService.generateKey`), then:

1. attests it with `clientDataHash` = SHA-256 of the activation code;
2. asserts with it, `clientDataHash` = SHA-256 of
   `frict-app-attest-enroll-v1\n<user_id>\n<code>\n<device_key>\n<approval_key>`,
   the keys base64url as the body carries them.

The body's `app_attest` holds `key_id` (the key ID re-encoded base64url),
`attestation` and `assertion`, as frict-server's
[device-protocol.md](https://github.com/frict-auth/frict-server/blob/main/docs/device-protocol.md#enroll-signed-with-device_key)
specifies.

This proves the genuine Frict app on a genuine iPhone sent these two public
keys for this user and code. It does not prove where the keys live: that
they are in the Secure Enclave rests on the app's own code, unlike Android,
where the Keystore attests each key.

A device without App Attest (`isSupported` false) can't enroll. The app
sets no App Attest environment entitlement, so development-signed builds
use Apple's development environment, which frict-server accepts only with
`FRICT_APP_ATTEST_ENV=development`; TestFlight and App Store builds use
production.

## Keys

Both keys are P-256 in the Secure Enclave (`kSecAttrTokenIDSecureEnclave`):
generated there, never exportable, usable only on this phone. Each signature
with the approval key asks for the user: the app passes no `LAContext` reuse
window.

| Key | `SecAccessControlCreateFlags` | Accessibility |
| --- | --- | --- |
| `device_key` | `.privateKeyUsage` | `AfterFirstUnlockThisDeviceOnly` |
| `approval_key`, "Face ID, Touch ID or passcode" (default) | `.privateKeyUsage`, `.userPresence` | `WhenPasscodeSetThisDeviceOnly` |
| `approval_key`, "Face ID or Touch ID only" | `.privateKeyUsage`, `.biometryCurrentSet` | `WhenPasscodeSetThisDeviceOnly` |

- The `device_key` needs no user, so background requests can sign after the
  first unlock.
- Every `approval_key` needs a passcode: without one it can't be created, and
  removing the passcode deletes it.
- "Face ID or Touch ID only" is invalidated when a finger is added or removed
  or Face ID is re-enrolled, as on Android.
- Unlike Android's "Fingerprint or screen lock", the passcode mode is **not**
  invalidated by biometric changes: Apple's `.userPresence` stays usable when
  fingers are added or removed or Face ID is re-enrolled.

### Simulator

The simulator has neither a Secure Enclave nor App Attest. Only a Debug
build for the simulator (`#if DEBUG && targetEnvironment(simulator)`) makes
software keychain keys instead, with no user check, and emulates App Attest
with software keys under a test CA (`TestAppAttester`), which frict-server
refuses because it is not Apple's root. Every other build has no software
path to choose. The unit job runs `ReleaseBuildTests` in the Release
configuration to show a Release build picks the Secure Enclave and
`DCAppAttestService`.
