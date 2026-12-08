#!/usr/bin/env bash
# Writes $GOOGLE_SERVICE_INFO_PLIST_BASE64 to the path given, refusing a plist for another bundle ID.
set -euo pipefail
out=$1 bundle_id=$2

base64 --decode <<<"$GOOGLE_SERVICE_INFO_PLIST_BASE64" > "$out"
actual=$(plutil -extract BUNDLE_ID raw -o - "$out")
if [[ "$actual" != "$bundle_id" ]]; then
  echo "::error::GOOGLE_SERVICE_INFO_PLIST_BASE64 is for bundle ID '$actual', not $bundle_id"
  exit 1
fi
