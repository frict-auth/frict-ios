#!/usr/bin/env bash
# Refuses an ASC_APP_ID that is not the app's numeric App Store Connect Apple ID.
set -euo pipefail

if [[ ! "${ASC_APP_ID:-}" =~ ^[0-9]+$ ]]; then
  echo "::error::ASC_APP_ID '${ASC_APP_ID:-}' is not numeric: it is the app's Apple ID from App Store Connect → App Information. See docs/release.md."
  exit 1
fi
