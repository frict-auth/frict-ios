# Releases

`.github/workflows/release.yml` runs on every push to `main`:

1. `version`: semantic-release reads the commits since the last `v*` tag. A
   `feat:` makes a minor release, a `fix:` or `perf:` a patch, a
   `BREAKING CHANGE:` footer a major one. It tags `vX.Y.Z` and creates the
   GitHub release. Otherwise nothing more runs.
2. `testflight` (environment `release`, macOS): fails naming every empty
   secret or variable or a non-numeric `ASC_APP_ID`, then imports the Apple
   Distribution identity into a keychain of its own, installs the App Store
   profile, writes
   `Frict/GoogleService-Info.plist` from its secret, archives with manual
   signing (`MARKETING_VERSION` `X.Y.Z`, `CURRENT_PROJECT_VERSION`
   `X*1000000 + Y*1000 + Z`, frict-android's versionCode) and exports an IPA.
   `scripts/release/verify-ipa.sh` refuses the IPA unless it is signed by an
   `Apple Distribution: … (25DWZ2G6YS)` identity, embeds an App Store profile
   of team `25DWZ2G6YS`, has `aps-environment` and
   `com.apple.developer.devicecheck.appattest-environment` `production`, the
   computed version and build, an app icon named `AppIcon`, and a
   `GoogleService-Info.plist` for `app.frict.ios`. Then `scripts/release/upload.sh` uploads it to TestFlight
   with `xcrun altool` and the App Store Connect API key, with
   `--output-format normal` (the
   [man page](https://keith.github.io/xcode-man-pages/altool.1.html)'s
   default, unstructured text), since with `json` Xcode 26.6's altool can
   abort writing its output (`Invalid type in JSON write (NSError)`) after a
   delivered upload. Its exit status decides nothing, since it can exit
   0 after a failed upload and crash after a delivered one. The upload counts
   as delivered only if the output has the `UPLOAD SUCCEEDED` banner and a
   `Delivery UUID`, and no `UPLOAD FAILED` or `ERROR:` line (and no error key,
   if stdout is JSON). These strings are what altool printed, not documented
   output. A crash after the banner is a warning.
   `scripts/release/wait-for-build.py` then polls App Store Connect's
   [`GET /v1/builds`](https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds)
   once a minute for the build of `ASC_APP_ID` with that build number and
   version, signing an ES256 token with the same key and `openssl`. It
   passes when the build's
   [`processingState`](https://developer.apple.com/documentation/appstoreconnectapi/build/attributes-data.dictionary)
   is `VALID` and fails on `FAILED` or `INVALID` (printing Apple's build
   record), on any HTTP error or non-JSON answer, and after 45 minutes
   without `VALID`. A last step deletes the keychain, profile and key
   whatever happened.

Only the release job sees the prod Firebase config: `.gitignore` keeps it out
of the repo and CI's `lint` job fails if it is committed, so Debug, e2e and
unsigned CI builds never register with prod Firebase. CI's `release-gates`
job runs the release scripts against a self-signed identity, a fake
profile, a stand-in `altool` and a stand-in App Store Connect API
(`scripts/release/fake-asc.py`, which checks the token's signature and
claims) and checks each refusal.

Release builds use `Config/Frict-Release.entitlements`; Debug builds keep
`Config/Frict.entitlements` (`aps-environment` development, no App Attest
entitlement, so App Attest uses Apple's sandbox).

## Setup (once, on the workstation)

Needs: the Apple Developer account (Admin), App Store Connect, the Firebase
console of project `frict-auth`, `gh` as a repository admin, and OpenSSL 3.
Every file goes in one directory per certificate year, kept in the password
manager; none goes in a repo. Prerequisites from the iOS TestFlight plan:
App ID `app.frict.ios` with Push Notifications and App Attest ticked, the
iOS app registered in Firebase with the APNs key uploaded, and the App Store
Connect app record.

### 1. Baseline tag

semantic-release counts from the last tag; without one, the first push to
`main` releases every `feat:` since the first commit as 1.0.0. `v0.0.0`
on the commit before `release.yml` landed makes the first `feat:` release
0.1.0. Skips itself once the tag exists:

```
(
set -e
export GH_PAGER=cat
R=frict-auth/frict-ios
if gh api "repos/$R/git/ref/tags/v0.0.0" > /dev/null 2>&1; then
  echo "v0.0.0 exists"
else
  SHA=$(gh api "repos/$R/commits/main" --jq .sha)
  gh api "repos/$R/git/refs" -f ref=refs/tags/v0.0.0 -f sha="$SHA" --jq .object.sha
fi
)
```

### 2. Key and certificate signing request

```
(
set -e
: "${EMAIL:?set EMAIL to the Apple Developer account email}"
D=~/frict-ios-signing/$(date +%Y)
mkdir -p "$D" && cd "$D" && umask 077
test -e dist.key || openssl genrsa -out dist.key 2048
openssl req -new -key dist.key -out dist.csr -subj "/emailAddress=$EMAIL/CN=Frict Distribution/C=FR"
echo "upload $D/dist.csr"
)
```

Apple Developer → Certificates → **+** → **Apple Distribution** → upload
`dist.csr` → download `distribution.cer` into the same directory.

### 3. The .p12

```
(
set -e
D=~/frict-ios-signing/$(date +%Y)
cd "$D" && umask 077
test -s distribution.cer || { echo "download distribution.cer into $D first"; exit 1; }
openssl x509 -inform DER -in distribution.cer -out dist.pem
openssl x509 -in dist.pem -noout -subject -enddate
openssl x509 -in dist.pem -noout -subject | grep -q 'OU *= *25DWZ2G6YS' ||
  { echo "not a certificate of team 25DWZ2G6YS"; exit 1; }
openssl pkcs12 -export -inkey dist.key -in dist.pem -out dist.p12
)
```

`pkcs12 -export` asks for the export password: that is
`IOS_DIST_P12_PASSWORD`. OpenSSL 3's default algorithms are what CI's
`release-gates` job imports on the release runner's macOS.

### 4. App Store profile

Apple Developer → Profiles → **+** → Distribution, **App Store Connect** →
App ID `app.frict.ios` → the certificate of step 2 → name `Frict App Store`
→ download it into the same directory as `Frict_App_Store.mobileprovision`.
Check it carries the team, the production push environment and App Attest:

```
(
set -e
D=~/frict-ios-signing/$(date +%Y)
P="$D/Frict_App_Store.mobileprovision"
test -s "$P" || { echo "download the profile to $P first"; exit 1; }
openssl smime -verify -noverify -inform DER -in "$P" 2> /dev/null > "$D/profile.plist"
grep -A2 -E 'TeamIdentifier|aps-environment|appattest-environment|ExpirationDate' "$D/profile.plist"
grep -q 'com.apple.developer.devicecheck.appattest-environment' "$D/profile.plist" ||
  { echo "no App Attest: tick it on the App ID, then make the profile again"; exit 1; }
)
```

A profile made before a capability was ticked lacks it; make a new one.

### 5. App Store Connect API key

App Store Connect → Users and Access → Integrations → App Store Connect API
→ Team Keys → **+** → name `frict-ios TestFlight upload`, access **App
Manager** → Generate. Download `AuthKey_<KEY ID>.p8` (once only) into the same
directory; note the Key ID and the Issuer ID shown above the list. The job
uses this key to upload and to read the build's processing state.

### 6. Firebase config

Firebase console → project `frict-auth` → Project settings → Your apps →
`app.frict.ios` → download `GoogleService-Info.plist` into the same directory.

### 7. `release` environment, secrets and variables

```
(
set -e
export GH_PAGER=cat
: "${ASC_KEY_ID:?set ASC_KEY_ID}" "${ASC_ISSUER_ID:?set ASC_ISSUER_ID}"
R=frict-auth/frict-ios
D=~/frict-ios-signing/$(date +%Y)
for f in dist.p12 Frict_App_Store.mobileprovision "AuthKey_$ASC_KEY_ID.p8" GoogleService-Info.plist; do
  test -s "$D/$f" || { echo "missing $D/$f"; exit 1; }
done
grep -q '<string>app.frict.ios</string>' "$D/GoogleService-Info.plist" ||
  { echo "GoogleService-Info.plist is not app.frict.ios's"; exit 1; }

gh api -X PUT repos/$R/environments/release \
  -F 'deployment_branch_policy[protected_branches]=false' \
  -F 'deployment_branch_policy[custom_branch_policies]=true' > /dev/null
policies() { gh api repos/$R/environments/release/deployment-branch-policies --jq '.branch_policies[].name'; }
policies | grep -qx main || gh api -X POST repos/$R/environments/release/deployment-branch-policies \
  -f name=main -f type=branch > /dev/null
policies

base64 -w0 "$D/dist.p12" | gh secret set IOS_DIST_P12_BASE64 --env release -R $R
gh secret set IOS_DIST_P12_PASSWORD --env release -R $R
base64 -w0 "$D/Frict_App_Store.mobileprovision" | gh secret set IOS_PROFILE_BASE64 --env release -R $R
base64 -w0 "$D/AuthKey_$ASC_KEY_ID.p8" | gh secret set ASC_KEY_P8_BASE64 --env release -R $R
base64 -w0 "$D/GoogleService-Info.plist" | gh secret set GOOGLE_SERVICE_INFO_PLIST_BASE64 --env release -R $R
gh variable set ASC_KEY_ID --env release -R $R --body "$ASC_KEY_ID"
gh variable set ASC_ISSUER_ID --env release -R $R --body "$ASC_ISSUER_ID"
gh secret list --env release -R $R
gh variable list --env release -R $R
)
```

`gh secret set IOS_DIST_P12_PASSWORD` prompts, so the password stays out of
shell history. The policy listing must print only `main`.

### 8. App Apple ID

App Store Connect → Apps → Frict → App Information → General Information →
**Apple ID**: the number App Store Connect gave the app record (the `id…` in
its App Store URL). `altool --upload-package` needs it as `--apple-id`.

```
(
set -e
export GH_PAGER=cat
: "${ASC_APP_ID:?set ASC_APP_ID to the app's Apple ID}"
[[ "$ASC_APP_ID" =~ ^[0-9]+$ ]] || { echo "ASC_APP_ID must be digits only"; exit 1; }
gh variable set ASC_APP_ID --env release -R frict-auth/frict-ios --body "$ASC_APP_ID"
gh variable list --env release -R frict-auth/frict-ios
)
```

### 9. First release

The first `feat:` or `fix:` merged after `release.yml` releases 0.1.0 and
uploads build 1000. The job stays running until App Store Connect has
processed it, so a green run means internal testers can install it. TestFlight builds expire after 90 days; a `fix:` release
replaces one.

## Yearly renewal

The Apple Distribution certificate expires (`openssl x509 -enddate` in step
3 prints when) and its profile with it; the release job then fails at
`archive`. Before then, in the new year's directory: steps 2, 3 and 4 (a new
key, certificate and profile), then

```
(
set -e
export GH_PAGER=cat
R=frict-auth/frict-ios
D=~/frict-ios-signing/$(date +%Y)
for f in dist.p12 Frict_App_Store.mobileprovision; do
  test -s "$D/$f" || { echo "missing $D/$f"; exit 1; }
done
base64 -w0 "$D/dist.p12" | gh secret set IOS_DIST_P12_BASE64 --env release -R $R
gh secret set IOS_DIST_P12_PASSWORD --env release -R $R
base64 -w0 "$D/Frict_App_Store.mobileprovision" | gh secret set IOS_PROFILE_BASE64 --env release -R $R
gh secret list --env release -R $R
)
```

After the next release uploads, revoke the old certificate (Apple Developer
→ Certificates). The API key, Firebase config and variables don't expire.
