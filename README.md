# frict-ios

The iOS app for [Frict](https://github.com/frict-auth/frict-server), a
self-hosted push second factor that implements the enrollment-and-push subset
of Duo's Auth API. The Android app is
[frict-android](https://github.com/frict-auth/frict-android).

Native Swift and SwiftUI, iOS 17 and later, bundle id `app.frict.ios`. One
third-party dependency: Firebase Messaging, for push (FCM forwards
frict-server's pushes to APNs); see [docs/app.md](docs/app.md#push).

## Get the app

Frict for iPhone is in public testing on TestFlight:
<https://testflight.apple.com/join/SZGZdw3s>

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
because App Attest is emulated, and three enrolled through the server's own
enroll handler trusting the test root: one approves, denies, reports and
removes; one is removed while the server is unreachable and retried; one
gets pushes, built by the server's FCM sender and delivered with
`simctl push`, which a UI test taps. The e2e job blocks the simulator's asset
update hosts and fails if its trustd updated the trust store anyway. How the
app behaves: [docs/app.md](docs/app.md).

Releases go to TestFlight from `main`: [docs/release.md](docs/release.md).

## The project file

`Frict.xcodeproj` uses Xcode's synchronized folders: every file under
`Frict/` belongs to the app, every file under `FrictTests/` to the unit tests
and every file under `FrictUITests/` to the UI tests. Adding, renaming or
deleting a file needs no change to `project.pbxproj`; only build settings,
targets and packages do.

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

## App icon

`art/icon.svg` is frict-android's `art/icon.svg`, copied unchanged. After
changing it, re-render the 1024x1024 App Store icon (no alpha) into
`Frict/Assets.xcassets/AppIcon.appiconset/` (needs docker); Xcode makes the
other sizes:

```
docker build -t frict-art art
docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/w" -w /w frict-art art/render.sh
```

Duo is a trademark of Cisco Systems, Inc. Frict is not affiliated with or endorsed by Cisco or Duo.
