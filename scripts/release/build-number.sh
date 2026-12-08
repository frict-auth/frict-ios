#!/usr/bin/env bash
# Prints CFBundleVersion for release X.Y.Z: X*1000000 + Y*1000 + Z, frict-android's versionCode.
set -euo pipefail

if [[ ! "${1:-}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]]; then
  echo "::error::version '${1:-}' is not X.Y.Z with Y and Z below 1000" >&2
  exit 1
fi
echo $(( BASH_REMATCH[1] * 1000000 + BASH_REMATCH[2] * 1000 + BASH_REMATCH[3] ))
