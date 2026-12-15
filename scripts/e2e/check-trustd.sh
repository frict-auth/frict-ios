#!/usr/bin/env bash
# Fails if the simulator's trustd installed a trust-store update during the e2e: it blocks every TLS
# trust evaluation for about a minute while it does.
#
# Usage: scripts/e2e/check-trustd.sh TRUSTD_LOG   (simctl spawn UDID log show --style compact)
set -euo pipefail
[[ $# -eq 1 ]] || { sed -n '2,5p' "$0"; exit 2; }
n=$(grep -c 'trustd\[' "$1") || { echo "e2e: $1 has no trustd lines" >&2; exit 1; }
lines=$(grep -E 'Pinning database should update|finished update to version' "$1") ||
  { echo "trustd: $n log lines, no trust-store update"; exit 0; }
echo "e2e: the simulator's trustd updated its trust store from $(head -1 <<<"$lines" | cut -c1-23)" \
  "to $(tail -1 <<<"$lines" | cut -c1-23); TLS trust evaluations stall meanwhile:" >&2
echo "$lines" >&2
exit 1
