#!/usr/bin/env bash
# Exits 1 naming every environment variable given as an argument that is empty or unset.
set -euo pipefail

missing=()
for name in "$@"; do
  [[ -n "${!name:-}" ]] || missing+=("$name")
done
if (( ${#missing[@]} )); then
  echo "::error::missing from the release environment: ${missing[*]}. See docs/release.md."
  exit 1
fi
