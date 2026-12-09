#!/usr/bin/env bash
# Refuses an IPA that TestFlight must not get: not signed by an Apple Distribution identity of the
# team, not an App Store profile, development entitlements, wrong version, no app icon, or no
# Firebase config.
# Usage: verify-ipa.sh IPA TEAM_ID BUNDLE_ID VERSION BUILD
set -euo pipefail
ipa=$1 team=$2 bundle_id=$3 version=$4 build=$5

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
refusals=()
refuse() { refusals+=("$1"); }

# expect FILE KEY VALUE: refuses unless the plist's value at KEY (PlistBuddy :a:b form) is VALUE.
expect() {
  local actual
  actual=$(/usr/libexec/PlistBuddy -c "Print :$2" "$1" 2> /dev/null) || actual="<absent>"
  [[ "$actual" == "$3" ]] || refuse "$(basename "$1") $2 is '$actual', not '$3'"
}

ditto -x -k "$ipa" "$work"
app="$work/Payload/Frict.app"
codesign --verify --strict --deep "$app"

authority=$(codesign -d -vv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)
[[ "$authority" == "Apple Distribution: "*" ($team)" ]] ||
  refuse "signed by '$authority', not an Apple Distribution identity of team $team"
codesign -d --extract-certificates="$work/cert" "$app"
subject=$(openssl x509 -inform DER -in "$work/cert0" -noout -subject)
[[ "$subject" =~ OU\ ?=\ ?$team(,|/|$) ]] || refuse "signing certificate subject '$subject' lacks OU=$team"

security cms -D -i "$app/embedded.mobileprovision" > "$work/profile.plist"
expect "$work/profile.plist" TeamIdentifier:0 "$team"
expect "$work/profile.plist" Entitlements:get-task-allow false
if /usr/libexec/PlistBuddy -c "Print :ProvisionedDevices" "$work/profile.plist" > /dev/null 2>&1; then
  refuse "embedded.mobileprovision lists devices: not an App Store profile"
fi

codesign -d --entitlements - --xml "$app" > "$work/entitlements.plist"
expect "$work/entitlements.plist" application-identifier "$team.$bundle_id"
expect "$work/entitlements.plist" com.apple.developer.team-identifier "$team"
expect "$work/entitlements.plist" aps-environment production
expect "$work/entitlements.plist" com.apple.developer.devicecheck.appattest-environment production
if /usr/libexec/PlistBuddy -c "Print :get-task-allow" "$work/entitlements.plist" 2> /dev/null | grep -qx true; then
  refuse "entitlements.plist get-task-allow is true"
fi

expect "$app/Info.plist" CFBundleIdentifier "$bundle_id"
expect "$app/Info.plist" CFBundleShortVersionString "$version"
expect "$app/Info.plist" CFBundleVersion "$build"
expect "$app/Info.plist" CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName AppIcon

if [[ -f "$app/GoogleService-Info.plist" ]]; then
  expect "$app/GoogleService-Info.plist" BUNDLE_ID "$bundle_id"
else
  refuse "GoogleService-Info.plist is missing from the app: push would never register"
fi

if (( ${#refusals[@]} )); then
  for r in "${refusals[@]}"; do echo "::error::refused: $r"; done
  exit 1
fi
echo "$ipa: $authority, team $team, $version ($build), App Store profile, production entitlements"
