#!/usr/bin/env bash
# Undoes install-signing.sh and deletes the App Store Connect key; safe to run after a partial install.
# Env: KEYCHAIN, PROFILE_UUID (may be empty), ASC_KEYS_DIR.
set -euo pipefail
: "${KEYCHAIN:?}" "${ASC_KEYS_DIR:?}"

if [[ -e "$KEYCHAIN" ]]; then
  security delete-keychain "$KEYCHAIN"
fi
if [[ -n "${PROFILE_UUID:-}" ]]; then
  rm -f "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/$PROFILE_UUID.mobileprovision"
fi
rm -rf "$ASC_KEYS_DIR"
