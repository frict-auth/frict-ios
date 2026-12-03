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
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' CODE_SIGNING_ALLOWED=NO
xcrun swift-format lint --strict --recursive Frict FrictTests
```

CI (`.github/workflows/ci.yml`) runs the same on GitHub's macOS runners, plus
an unsigned Release device build, CodeQL, and an e2e enrollment against a
real frict-server (`scripts/e2e.sh`; needs Go). How the app behaves:
[docs/app.md](docs/app.md).

## The project file

`Frict.xcodeproj` uses Xcode's synchronized folders: every file under
`Frict/` belongs to the app and every file under `FrictTests/` to the unit
tests. Adding, renaming or deleting a file needs no change to
`project.pbxproj`; only build settings and targets do.

## Signing vectors

`FrictTests/signing-vectors.json` is made by frict-server's own signing and
verification code, so the unit tests prove both sides build the same signed
bytes and `Authorization` header. After a protocol change, regenerate it
(needs docker):

```
scripts/gen-signing-vectors.sh ../frict-server
```
