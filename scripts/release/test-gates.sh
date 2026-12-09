#!/usr/bin/env bash
# Runs the release job's scripts against a throwaway self-signed identity and fake profile: a
# correct IPA passes, and each defect is refused for its own reason. macOS only.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
team=25DWZ2G6YS other_team=ZZZZZZZZZZ bundle=app.frict.ios version=1.2.3 build=1002003

work=$(mktemp -d)
export KEYCHAIN="$work/frict-signing.keychain-db" ASC_KEYS_DIR="$work/private_keys"
PROFILE_UUID=
cleanup() { PROFILE_UUID="$PROFILE_UUID" "$here/remove-signing.sh"; rm -rf "$work"; }
trap cleanup EXIT

# The p12 is made as the owner makes it in docs/release.md: OpenSSL 3, default algorithms.
openssl="$(brew --prefix openssl@3)/bin/openssl"
"$openssl" version
bash --version | head -n 1

# identity NAME CN OU: a self-signed code-signing certificate and key, exported as NAME.p12.
identity() {
  "$openssl" req -x509 -newkey rsa:2048 -nodes -days 1 -keyout "$work/$1.key" -out "$work/$1.pem" \
    -subj "/CN=$2/OU=$3/O=Frict test/C=FR" \
    -addext keyUsage=critical,digitalSignature -addext extendedKeyUsage=critical,codeSigning 2> /dev/null
  "$openssl" pkcs12 -export -inkey "$work/$1.key" -in "$work/$1.pem" -out "$work/$1.p12" -passout pass:test
}

# profile OUT TEAM GET_TASK_ALLOW [DEVICE]: a CMS-signed plist shaped like a provisioning profile.
profile() {
  local plist="$work/profile.plist" pb=/usr/libexec/PlistBuddy
  rm -f "$plist"
  $pb -c "Add :UUID string $(uuidgen)" -c "Add :Name string Frict test" \
    -c "Add :TeamIdentifier array" -c "Add :TeamIdentifier:0 string $2" \
    -c "Add :Entitlements dict" -c "Add :Entitlements:get-task-allow bool $3" \
    -c "Add :Entitlements:application-identifier string $2.$bundle" "$plist" > /dev/null
  if [[ -n "${4:-}" ]]; then
    $pb -c "Add :ProvisionedDevices array" -c "Add :ProvisionedDevices:0 string $4" "$plist"
  fi
  "$openssl" cms -sign -nodetach -binary -outform DER -signer "$work/dist.pem" -inkey "$work/dist.key" \
    -in "$plist" -out "$1"
}

# entitlements OUT TEAM APS [APP_ATTEST]
entitlements() {
  local pb=/usr/libexec/PlistBuddy
  rm -f "$1"
  $pb -c "Add :application-identifier string $2.$bundle" \
    -c "Add :com.apple.developer.team-identifier string $2" \
    -c "Add :aps-environment string $3" -c "Add :get-task-allow bool false" "$1" > /dev/null
  if [[ -n "${4:-}" ]]; then
    $pb -c "Add :com.apple.developer.devicecheck.appattest-environment string $4" "$1"
  fi
}

# ipa OUT IDENTITY ENTITLEMENTS PROFILE BUILD FIREBASE_BUNDLE_ID [ICON_NAME]: a signed app bundle,
# zipped as an IPA.
ipa() {
  local root="$work/ipa" app="$work/ipa/Payload/Frict.app" pb=/usr/libexec/PlistBuddy
  rm -rf "$root"
  mkdir -p "$app"
  cp /usr/bin/true "$app/Frict"
  $pb -c "Add :CFBundleExecutable string Frict" -c "Add :CFBundleIdentifier string $bundle" \
    -c "Add :CFBundleShortVersionString string $version" -c "Add :CFBundleVersion string $5" \
    "$app/Info.plist" > /dev/null
  if [[ -n "${7-AppIcon}" ]]; then
    $pb -c "Add :CFBundleIcons dict" -c "Add :CFBundleIcons:CFBundlePrimaryIcon dict" \
      -c "Add :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName string ${7-AppIcon}" \
      "$app/Info.plist" > /dev/null
  fi
  cp "$4" "$app/embedded.mobileprovision"
  if [[ -n "$6" ]]; then
    $pb -c "Add :BUNDLE_ID string $6" "$app/GoogleService-Info.plist" > /dev/null
  fi
  codesign --force --sign "$2" --keychain "$KEYCHAIN" --entitlements "$3" "$app"
  (cd "$root" && ditto -c -k --keepParent Payload "$1")
}

failures=0
passed() {
  local name=$1 out
  shift
  if out=$("$@" 2>&1); then
    echo "ok   $name: passed"
  else
    echo "FAIL $name: refused, expected to pass:"; echo "$out"; failures=$((failures + 1))
  fi
}
refused() {
  local name=$1 want=$2 out
  shift 2
  if out=$("$@" 2>&1); then
    echo "FAIL $name: passed, expected a refusal:"; echo "$out"; failures=$((failures + 1))
  elif grep -qF -- "$want" <<<"$out"; then
    echo "ok   $name: refused: $(grep -F -- "$want" <<<"$out" | head -n 1)"
  else
    echo "FAIL $name: refused without '$want':"; echo "$out"; failures=$((failures + 1))
  fi
}

identity dist "Apple Distribution: Frict Test ($team)" "$team"
identity other "Apple Distribution: Other Team ($other_team)" "$other_team"
identity dev "Apple Development: Frict Test ($team)" "$team"
profile "$work/appstore.mobileprovision" "$team" false
profile "$work/other.mobileprovision" "$other_team" false
profile "$work/dev.mobileprovision" "$team" true 00008110-000000000000001E

refused "missing secret" "missing from the release environment: IOS_PROFILE_BASE64 ASC_KEY_ID" \
  env IOS_DIST_P12_BASE64=x IOS_PROFILE_BASE64= ASC_KEY_ID= \
  "$here/check-inputs.sh" IOS_DIST_P12_BASE64 IOS_PROFILE_BASE64 ASC_KEY_ID
refused "missing ASC_APP_ID" "missing from the release environment: ASC_APP_ID" \
  env ASC_APP_ID= "$here/check-inputs.sh" ASC_APP_ID
refused "ASC_APP_ID not numeric" "ASC_APP_ID 'app.frict.ios' is not numeric" \
  env ASC_APP_ID=app.frict.ios "$here/check-app-id.sh"
passed "ASC_APP_ID numeric" env ASC_APP_ID=6739012345 "$here/check-app-id.sh"
refused "version not X.Y.Z" "is not X.Y.Z" "$here/build-number.sh" 1.1000.0

PROFILE_UUID=$(IOS_DIST_P12_BASE64=$(base64 -i "$work/dist.p12") IOS_DIST_P12_PASSWORD=test \
  IOS_PROFILE_BASE64=$(base64 -i "$work/appstore.mobileprovision") "$here/install-signing.sh")
echo "installed profile $PROFILE_UUID into $KEYCHAIN"
for name in other dev; do
  security import "$work/$name.p12" -k "$KEYCHAIN" -f pkcs12 -P test -T /usr/bin/codesign > /dev/null
done

refused "Firebase config for another app" "is for bundle ID 'app.frict.android'" \
  env GOOGLE_SERVICE_INFO_PLIST_BASE64="$(printf '%s' '<plist><dict><key>BUNDLE_ID</key><string>app.frict.android</string></dict></plist>' | base64)" \
  "$here/write-firebase-config.sh" "$work/GoogleService-Info.plist" "$bundle"

# export_options_check: refuses unless export-options.sh writes each key with the release job's value.
export_options_check() {
  local plist="$work/ExportOptions.plist" key_value key want got bad=()
  "$here/export-options.sh" "$plist" "$team" "$bundle" "$PROFILE_UUID"
  for key_value in "method=app-store-connect" "destination=export" "signingStyle=manual" \
    "signingCertificate=Apple Distribution" "teamID=$team" "manageAppVersionAndBuildNumber=false" \
    "provisioningProfiles:$bundle=$PROFILE_UUID"; do
    key=${key_value%%=*} want=${key_value#*=}
    got=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2> /dev/null) || got="<absent>"
    [[ "$got" == "$want" ]] || bad+=("$key is '$got', not '$want'")
  done
  if (( ${#bad[@]} )); then
    printf 'ExportOptions.plist %s\n' "${bad[@]}"
    return 1
  fi
}
passed "ExportOptions.plist maps $bundle to the profile UUID" export_options_check

good_id="Apple Distribution: Frict Test ($team)"
entitlements "$work/good.entitlements" "$team" production production
entitlements "$work/no-attest.entitlements" "$team" production
entitlements "$work/aps-dev.entitlements" "$team" development production
entitlements "$work/other.entitlements" "$other_team" production production
verify() { "$here/verify-ipa.sh" "$1" "$team" "$bundle" "$version" "$build"; }

ipa "$work/good.ipa" "$good_id" "$work/good.entitlements" "$work/appstore.mobileprovision" "$build" "$bundle"
passed "correct IPA" verify "$work/good.ipa"

ipa "$work/t.ipa" "$good_id" "$work/good.entitlements" "$work/appstore.mobileprovision" "$build" "$bundle" ""
refused "no app icon" "CFBundlePrimaryIcon:CFBundleIconName is '<absent>', not 'AppIcon'" verify "$work/t.ipa"

ipa "$work/t.ipa" "$good_id" "$work/good.entitlements" "$work/appstore.mobileprovision" "$build" ""
refused "missing GoogleService-Info.plist" "GoogleService-Info.plist is missing" verify "$work/t.ipa"

ipa "$work/t.ipa" "Apple Distribution: Other Team ($other_team)" "$work/other.entitlements" \
  "$work/other.mobileprovision" "$build" "$bundle"
refused "wrong team" "not an Apple Distribution identity of team $team" verify "$work/t.ipa"

ipa "$work/t.ipa" "$good_id" "$work/no-attest.entitlements" "$work/appstore.mobileprovision" "$build" "$bundle"
refused "missing App Attest entitlement" "appattest-environment is '<absent>'" verify "$work/t.ipa"

ipa "$work/t.ipa" "$good_id" "$work/aps-dev.entitlements" "$work/appstore.mobileprovision" "$build" "$bundle"
refused "aps-environment development" "aps-environment is 'development'" verify "$work/t.ipa"

ipa "$work/t.ipa" "Apple Development: Frict Test ($team)" "$work/good.entitlements" \
  "$work/appstore.mobileprovision" "$build" "$bundle"
refused "Apple Development identity" "not an Apple Distribution identity" verify "$work/t.ipa"

ipa "$work/t.ipa" "$good_id" "$work/good.entitlements" "$work/dev.mobileprovision" "$build" "$bundle"
refused "development profile" "lists devices: not an App Store profile" verify "$work/t.ipa"

ipa "$work/t.ipa" "$good_id" "$work/good.entitlements" "$work/appstore.mobileprovision" 1 "$bundle"
refused "wrong build number" "CFBundleVersion is '1', not '$build'" verify "$work/t.ipa"

# wait-for-build.py against fake-asc.py, which answers only requests signed by the test key.
mkdir -p "$work/asc-keys"
"$openssl" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$work/asc-keys/AuthKey_KEYID12345.p8"
"$openssl" pkey -in "$work/asc-keys/AuthKey_KEYID12345.p8" -pubout -out "$work/asc-key.pub"
wait_for_build() {
  env ASC_KEY_ID=KEYID12345 ASC_ISSUER_ID=69a6de7e-0000-47e3-e053-5b8c7c11a4d1 ASC_APP_ID=6739012345 \
    ASC_KEYS_DIR="$work/asc-keys" VERSION=$version BUILD=$build WAIT_TIMEOUT=3 WAIT_INTERVAL=1 \
    python3 -I "$here/fake-asc.py" "$1" "$work/asc-key.pub" -- python3 -I "$here/wait-for-build.py"
}
passed "build PROCESSING, then VALID" wait_for_build valid
refused "build FAILED" "Apple refused it, processingState FAILED" wait_for_build failed
refused "build never listed" "not VALID after 3 s (last: not listed yet)" wait_for_build absent
refused "HTML instead of JSON" "response is not a JSON:API document" wait_for_build html
refused "HTTP 500" "HTTP 500 from App Store Connect" wait_for_build error

# A stand-in xcrun: altool uploads only given the arguments the altool man page's --upload-package
# synopsis requires for API-key auth, and the key file where --api-key looks. Otherwise it fails as
# Xcode 26's altool can: an ERROR line on stderr and exit status 0. FAKE_ALTOOL picks how an upload
# ends: ok, crash-after-success (release v0.0.4's output: banner, then abort with empty stdout),
# failed-crash (UPLOAD FAILED, then abort) or no-banner (abort before any banner).
mkdir -p "$work/bin"
cat > "$work/bin/xcrun" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == altool && "$2" == --upload-package && -f "$3" ]] || { echo "ERROR: bad call: $*" >&2; exit 0; }
shift 3
declare -a want=(--platform ios --apple-id 6739012345 --bundle-id app.frict.ios --bundle-version 1002003
  --bundle-short-version-string 1.2.3 --api-key KEYID12345 --api-issuer 69a6de7e-0000-47e3-e053-5b8c7c11a4d1
  --output-format normal)
args=" $* "
for ((i = 0; i < ${#want[@]}; i += 2)); do
  [[ "$args" == *" ${want[i]} ${want[i + 1]} "* ]] ||
    { echo "2026-12-08 ERROR: [altool] Expected ${want[i]} ${want[i + 1]}, got: $*" >&2; exit 0; }
done
[[ -s "$API_PRIVATE_KEYS_DIR/AuthKey_KEYID12345.p8" ]] ||
  { echo "ERROR: Could not locate the private key file (-18000)" >&2; exit 0; }
echo "Running altool at path '/fake/altool'..." >&2
crash() {
  echo "*** Terminating app due to uncaught exception 'NSInvalidArgumentException', reason: 'Invalid type in JSON write (NSError)'" >&2
  echo "libc++abi: terminating due to uncaught exception of type NSException" >&2
  kill -ABRT $$
}
banner() {
  printf '%s\n' "2026-12-09 14:12:23.451  INFO: [ContentDelivery.Uploader.7F501D9C0] " \
    "==========================================" "$1" "$2" "==========================================" >&2
}
case "${FAKE_ALTOOL:-ok}" in
  ok) banner "UPLOAD SUCCEEDED with no errors" "Delivery UUID: 152398f5-6342-4316-90fe-2fdfb8e91e65" ;;
  crash-after-success)
    banner "UPLOAD SUCCEEDED with no errors, 1 warning" "Delivery UUID: 152398f5-6342-4316-90fe-2fdfb8e91e65"
    crash ;;
  failed-crash) banner "UPLOAD FAILED with 1 error" "Delivery UUID: 152398f5-6342-4316-90fe-2fdfb8e91e65"; crash ;;
  no-banner) crash ;;
esac
FAKE
chmod +x "$work/bin/xcrun"
upload() {
  PATH="$work/bin:$PATH" ASC_KEY_P8_BASE64=$(printf 'fake key' | base64) ASC_KEY_ID=KEYID12345 \
    ASC_ISSUER_ID=69a6de7e-0000-47e3-e053-5b8c7c11a4d1 BUNDLE_ID=$bundle VERSION=$version BUILD=$build \
    ASC_APP_ID=6739012345 "$@" "$here/upload.sh" "$work/good.ipa" "$work/upload"
}
# upload_then_wait MODE WANT: as the release job's steps run, the wait only after a delivered upload,
# whose output has WANT.
upload_then_wait() {
  local out
  out=$(upload env FAKE_ALTOOL="$1" 2>&1) || { echo "$out"; return 1; }
  grep -F -- "$2" <<<"$out" || { echo "$out"; echo "no '$2'"; return 1; }
  wait_for_build valid
}
passed "altool delivers, exit 0" upload_then_wait ok "delivered: Delivery UUID: 152398f5"
passed "altool aborts after UPLOAD SUCCEEDED (v0.0.4)" upload_then_wait crash-after-success \
  "::warning::altool crashed (exit 134) after UPLOAD SUCCEEDED"
refused "altool aborts after UPLOAD FAILED" "altool: UPLOAD FAILED with 1 error" upload env FAKE_ALTOOL=failed-crash
refused "altool aborts before any banner" "printed no UPLOAD SUCCEEDED banner" upload env FAKE_ALTOOL=no-banner
refused "altool error on stderr, exit 0" "Expected --apple-id 6739012345" upload env ASC_APP_ID=1
printf '%s\n' "UPLOAD SUCCEEDED with no errors" "Delivery UUID: 152398f5-6342-4316-90fe-2fdfb8e91e65" \
  > "$work/banner.txt"
echo '{"product-errors":[{"code":-19241,"message":"Missing icon"}]}' > "$work/errors.json"
refused "JSON stdout with product-errors" 'altool reported product-errors: [{"code": -19241' \
  python3 -I "$here/check-upload.py" "$work/errors.json" "$work/banner.txt" 0

PROFILE_UUID="$PROFILE_UUID" "$here/remove-signing.sh"
if security list-keychains -d user | grep -qF "$KEYCHAIN" || [[ -e "$KEYCHAIN" ]]; then
  echo "FAIL remove-signing.sh left $KEYCHAIN"; failures=$((failures + 1))
else
  echo "ok   remove-signing.sh deleted the keychain"
fi
PROFILE_UUID=

echo "$failures failure(s)"
[[ "$failures" -eq 0 ]]
