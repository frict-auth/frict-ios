# frict-ios

The iOS app for [Frict](https://github.com/frict-auth/frict-server), a
Duo-compatible push MFA server for Authentik. The Android app is
[frict-android](https://github.com/frict-auth/frict-android).

Native Swift and SwiftUI, iOS 17 and later, bundle id `app.frict.ios`. No
third-party dependencies.

## Building and testing

Needs a Mac with Xcode 26.6, the version CI pins. No Apple Developer account:
simulator and unsigned device builds only.

```
xcodebuild test -project Frict.xcodeproj -scheme Frict \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5'
xcrun swift-format lint --strict --recursive Frict FrictTests
```

CI (`.github/workflows/ci.yml`) runs the same on GitHub's macOS runners, plus
an unsigned Release device build, CodeQL, and an e2e against a real
frict-server (`scripts/e2e.sh`; needs Go): an enrollment the server refuses
because App Attest is emulated, and one enrolled through the server's own
enroll handler trusting the test root, which approves, denies, reports and
removes. How the app behaves:
[docs/app.md](docs/app.md).

## The project file

`Frict.xcodeproj` uses Xcode's synchronized folders: every file under
`Frict/` belongs to the app and every file under `FrictTests/` to the unit
tests. Adding, renaming or deleting a file needs no change to
`project.pbxproj`; only build settings and targets do.

## Test vectors

frict-server's own code makes `FrictTests/signing-vectors.json` and
`FrictTests/app-attest-vectors.json`, so the unit tests prove both sides
build the same signed bytes, `Authorization` header, answer and removal
bodies, and App Attest client data. The App Attest file also holds the test CA the e2e job's simulator
attests under. After a protocol change, regenerate both at the commit in
`FRICT_SERVER_COMMIT` (`.github/workflows/ci.yml`; needs docker):

```
scripts/gen-vectors.sh ../frict-server <commit>
```
