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
- Enrolling creates both keys and sends the enroll request signed with
  `device_key`, with fid `no-fid` (no push yet). The account is saved once
  the server accepts; otherwise the new keys are deleted.
- Every request sends `Frict-App-Version: <CFBundleVersion>`. HTTP 426
  `app_update_required` shows "Update Frict" and does nothing else.

### Attestation

The request carries no `attestation`. frict-server requires an Android
Keystore attestation chain for both keys in every mode, so it refuses an
iPhone's enrollment (`401`, `bad_enroll_body` in its security log). App
Attest is not implemented.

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

The simulator has no Secure Enclave. Only a Debug build for the simulator
(`#if DEBUG && targetEnvironment(simulator)`) makes software keychain keys
instead, with no user check; every other build has no software path to
choose. The unit job runs `ReleaseBuildTests` in the Release configuration to
show a Release build picks the Secure Enclave.
