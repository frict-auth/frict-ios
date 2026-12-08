#!/usr/bin/env bash
# Writes the ExportOptions.plist for an App Store Connect IPA, manually signed with the profile given.
# Usage: export-options.sh OUT TEAM_ID BUNDLE_ID PROFILE_UUID
set -euo pipefail
out=$1 team=$2 bundle_id=$3 profile_uuid=$4

# PlistBuddy separates key paths with ':', so the bundle ID's dots stay in one key.
rm -f "$out"
/usr/libexec/PlistBuddy \
  -c "Add :method string app-store-connect" \
  -c "Add :destination string export" \
  -c "Add :signingStyle string manual" \
  -c "Add :signingCertificate string \"Apple Distribution\"" \
  -c "Add :teamID string $team" \
  -c "Add :manageAppVersionAndBuildNumber bool false" \
  -c "Add :provisioningProfiles dict" \
  -c "Add :provisioningProfiles:$bundle_id string $profile_uuid" \
  "$out" > /dev/null
