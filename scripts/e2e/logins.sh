#!/usr/bin/env bash
# Authentik's side of ApproveE2ETests: once LINK's user has enrolled, three logins in turn, each
# held open until the app answers. The app enrolls only once xcodebuild has built it, however long
# that takes, so the wait has no deadline: e2e.sh stops it when its tests end.
#
# Usage: scripts/e2e/logins.sh IOS_E2E LINK USER_ID API_URL API_HOSTNAME IKEY SECRET_FILE
set -euo pipefail
[[ $# -eq 7 ]] || { sed -n '2,6p' "$0"; exit 2; }
tool=$1 link=$2 user=$3
duo=("${@:4}")
until [[ $("$tool" status "${duo[@]}" "$link") == success ]]; do sleep 0.5; done
for _ in 1 2 3; do "$tool" auth "${duo[@]}" "$user"; done
