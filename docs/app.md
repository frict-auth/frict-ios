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

## Screens

- The account list shows pending sign-in requests first ("No sign-in
  requests" when there are none), then one compact row per account: label,
  host, and the unlock mode as icons (Face ID, plus a lock for "Face ID,
  Touch ID or passcode"), whose VoiceOver label names the mode. The
  explanation that the unlock mode is fixed is shown once, under the list.
- Remove is in each row's menu ("More for <label>").
- Every screen ends with Privacy policy (privacy.frict.app), About and
  `Frict <CFBundleShortVersionString> (<CFBundleVersion>)`. About shows the
  version, the copyright (Geoffrey Freeman), the GPLv3 and no-warranty
  notice, and links to the licence and to GitHub issues.
- Light or dark follows the system.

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
  the enroll request signed with `device_key`, with fid `no-fid`; the FID
  follows through `fid` as soon as the app has one (Push). The account is
  saved once the server accepts; otherwise the new keys are deleted.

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

## Approving

- While the app is in the foreground, it polls each account's `pending`,
  signed with its `device_key`, each account on its own task at the
  `poll_interval` its server sets (clamped to 1–60 s), so a slow or dead
  server delays only its own account. Polling stops in the background.
- Each account's oldest pending challenge is fetched with `challenge` and
  shown as a card: "For <label>", then what the server returned: user, IP
  address and Authentik's pushinfo fields (such as Application), each when
  not empty. Unlike Android, the card also shows the user.
- Approve, Deny (`cancel`) and Not me (`not_me`) each ask LocalAuthentication
  for the account's unlock mode (`.deviceOwnerAuthenticationWithBiometrics`
  for "Face ID or Touch ID only", `.deviceOwnerAuthentication` otherwise),
  with a reason naming the answer and the account. The approval_key is then
  read with that authenticated `LAContext`, and only the answer request is
  signed with it. Cancelling the prompt sends nothing.
- An answer the server refuses as already answered or expired (`409`) or
  unknown (`404`) is shown as such and not retried. A shown challenge that
  leaves `pending` is withdrawn.
- Pushes bring the app to a request without waiting for a poll (Push).

## Push

frict-server sends each push through FCM, which forwards it to APNs. On
iPhones it is a visible alert the server writes: "Sign-in request" / "Tap to
approve or deny", the same for every account, with no label, host, username,
IP or application. iOS shows it before any app code runs, so, unlike
Android, the app cannot hold back a push for a user it doesn't know.

- Firebase Messaging (Swift Package Manager, `firebase-ios-sdk` pinned to an
  exact version; the Messaging product only, no Analytics) registers by
  Firebase Installation ID (FID): `FirebaseMessagingInstallationIdEnabled`
  is on, auto-init and app delegate swizzling are off, and the app hands
  Firebase the APNs token itself.
- Firebase is configured from `GoogleService-Info.plist` in the app bundle.
  A build without one gets no pushes and polls; it logs that (`push`
  category).
- The FID belongs to the install, not an account. Once per launch with an
  account, the app asks to notify (only the first time shows a prompt),
  registers for remote notifications and with FCM, and sends each FID it is
  given, at launch and whenever it changes, to every account's
  `/device/v1/fid`, signed with that account's `device_key`. An account
  enrolled later gets the known FID right after its enrollment.
- A push's only field the app uses is `user_id`. Tapping it:
  - for the one account with that user ID, opens the account list and asks
    only that account's server for its request (`pending`, then
    `challenge`), shown as the server returns it, never the push's
    contents. A notification can outlive its request; the app then shows
    nothing for it.
  - for a pending removal (below), says "This account was removed." and
    retries the removal.
  - for no account, or more than one, does nothing and sends nothing.

  Opening the app still polls every account, as it always does when it
  comes to the foreground.
- A push while the app is open is shown as a banner; for a pending removal
  it also retries the removal.
- After the last account is removed the app unregisters its FID from FCM,
  even while removals are pending: a retry is signed with the kept
  `device_key` and needs no push, and a server that still holds a pending
  removal's enrollment would otherwise keep sending it sign-in alerts.

## Removal

- Remove asks for confirmation naming the account, then sends
  `/device/v1/remove` signed with its `device_key`.
- On `200` or `404` (already gone) the app deletes the saved account, then
  its two keys; the keys stay if the account can't be deleted. `401` is a
  failure like any other.
- If the server can't be reached or fails, the app says so and offers
  "Remove anyway" or Cancel.
- Remove anyway saves a pending removal (host, user ID and the
  `device_key`'s tag), then deletes the saved account, then its
  `approval_key`. The `device_key` stays so the server can still be told.
  A pending removal isn't shown and doesn't count toward the 10 accounts.
- Each time the app comes to the foreground, and when a push for its user ID
  arrives or is tapped, the app sends `remove` again, signed with the kept
  `device_key`. On `200` or `404` (already gone) it deletes the pending
  removal, then the `device_key`; any other answer, `401` included, keeps
  both for the next try. A pending removal whose `device_key` is gone is
  dropped without a request, as the server can no longer be told.
- After the last account, the app returns to enrollment.

## Key loss

- The app checks that the keychain holds both keys of every account each
  time it comes to the foreground, the approval_key before each answer and
  the `device_key` on each signed request.
- A lost key shows "This account can't approve sign-ins" on its row; tapping
  it explains why for that key and unlock mode and offers removal. Without
  the `device_key` the server can't be told, so removal ends in "Remove
  anyway", and nothing is retried.
- iOS deletes every approval_key when the passcode is turned off. A "Face
  ID or Touch ID only" key whose biometry changed may stay in the keychain
  but refuse to sign; that shows as "Cannot use the approval key".

## Minimum app version

- Every request sends `Frict-App-Version: <CFBundleVersion>`, outside the
  signed bytes.
- HTTP 426 `app_update_required` from an account's server shows an "Update
  Frict" banner on every screen; nothing else happens for that request: no
  retry, nothing removed or saved, no "Remove anyway". That server's next
  successful poll hides it. Frict has no App Store or TestFlight listing
  yet, so the banner has no link, unlike Android's Play button. A 426 at
  enrollment shows the same advice as the enrollment's error.

