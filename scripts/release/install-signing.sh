#!/usr/bin/env bash
# Imports the Apple Distribution identity into a new keychain at $KEYCHAIN, installs the
# provisioning profile, and prints the profile's UUID.
# Env: KEYCHAIN, IOS_DIST_P12_BASE64, IOS_DIST_P12_PASSWORD, IOS_PROFILE_BASE64.
set -euo pipefail
: "${KEYCHAIN:?}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077

base64 --decode <<<"$IOS_DIST_P12_BASE64" > "$work/dist.p12"
base64 --decode <<<"$IOS_PROFILE_BASE64" > "$work/profile.mobileprovision"

password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$password" "$KEYCHAIN"
security import "$work/dist.p12" -k "$KEYCHAIN" -f pkcs12 -P "$IOS_DIST_P12_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security >&2
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$KEYCHAIN" > /dev/null
read -ra others < <(security list-keychains -d user | tr -d '"')
security list-keychains -d user -s "$KEYCHAIN" "${others[@]}"
security find-identity -p codesigning "$KEYCHAIN" >&2

security cms -D -i "$work/profile.mobileprovision" > "$work/profile.plist"
uuid=$(plutil -extract UUID raw -o - "$work/profile.plist")
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
cp "$work/profile.mobileprovision" "$profiles/$uuid.mobileprovision"
echo "$uuid"
