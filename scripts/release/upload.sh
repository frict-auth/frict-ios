#!/usr/bin/env bash
# Uploads the IPA to TestFlight with the App Store Connect API key, then fails unless altool's
# output shows no error. Usage: upload.sh IPA OUT_DIR
# Env: ASC_KEY_P8_BASE64, ASC_KEY_ID, ASC_ISSUER_ID, ASC_APP_ID, ASC_KEYS_DIR, BUNDLE_ID, VERSION, BUILD.
set -euo pipefail
ipa=$1 out=$2
here=$(cd "$(dirname "$0")" && pwd)

(umask 077 && mkdir -p "$ASC_KEYS_DIR" &&
  base64 --decode <<<"$ASC_KEY_P8_BASE64" > "$ASC_KEYS_DIR/AuthKey_$ASC_KEY_ID.p8")
mkdir -p "$out"
status=0
API_PRIVATE_KEYS_DIR="$ASC_KEYS_DIR" xcrun altool --upload-package "$ipa" \
  --platform ios --apple-id "$ASC_APP_ID" --bundle-id "$BUNDLE_ID" \
  --bundle-version "$BUILD" --bundle-short-version-string "$VERSION" \
  --api-key "$ASC_KEY_ID" --api-issuer "$ASC_ISSUER_ID" \
  --output-format json --wait > "$out/altool.json" 2> "$out/altool.stderr" || status=$?
python3 -I "$here/check-upload.py" "$out/altool.json" "$out/altool.stderr"
if (( status != 0 )); then
  echo "::error::altool exited $status"
  exit "$status"
fi
