#!/usr/bin/env bash
# Enrolls from an iOS simulator against a real frict-server, built from a
# frict-server checkout, behind TLS the simulator trusts. Needs go and Xcode.
#
# Usage: scripts/e2e.sh FRICT_SERVER_DIR SIMULATOR_UDID OUT_DIR
set -euo pipefail
[[ $# -eq 3 ]] || { sed -n '2,6p' "$0"; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
server=$(cd "$1" && pwd)
udid=$2
out=$(mkdir -p "$3" && cd "$3" && pwd)
log=$out/frict-server.log
work=$(mktemp -d)
pids=()
cleanup() {
  [[ ${#pids[@]} -eq 0 ]] || kill "${pids[@]}"
  rm -rf "${work:?}"
}
trap cleanup EXIT

mkdir -p "$server/cmd/ios-e2e"
cp "$root/scripts/e2e/main.go" "$server/cmd/ios-e2e/"
(cd "$server" && go build -o "$work/frict-server" ./cmd/frict-server && go build -o "$work/ios-e2e" ./cmd/ios-e2e)

ikey=DIFRICTIOSE2E000000
api=localhost:8443
(umask 077 && head -c 30 /dev/urandom | base64 >"$work/secret")
# frict-server's most relaxed attestation mode: it still requires an Android chain.
FRICT_LISTEN=127.0.0.1:8080 FRICT_API_HOSTNAME=$api FRICT_CLIENT_ID=$ikey \
  FRICT_CLIENT_SECRET_FILE="$work/secret" FRICT_DB_PATH="$work/frict.db" \
  FRICT_ATTESTATION=emulator FRICT_APP_SIGNING_CERTS="$(printf '0%.0s' {1..64})" \
  "$work/frict-server" 2>"$log" &
pids+=($!)
"$work/ios-e2e" tls "$work" 127.0.0.1:8443 http://127.0.0.1:8080 2>"$out/tls.log" &
pids+=($!)
for _ in $(seq 60); do
  [[ -s $work/ca.pem ]] && curl -s -o /dev/null --cacert "$work/ca.pem" "https://$api/" && break
  sleep 0.5
done
cp "$work/ca.pem" "$out/"

link=$("$work/ios-e2e" enroll http://127.0.0.1:8080 "$api" "$ikey" "$work/secret" ios-e2e)
echo "activation link: $link"
user_id=$(sed -n 's/.*user_id=\(DU[A-Z2-7]\{26\}\).*/\1/p' <<<"$link")

xcrun simctl bootstatus "$udid" -b
xcrun simctl keychain "$udid" add-root-cert "$work/ca.pem"
TEST_RUNNER_FRICT_E2E_LINK=$link xcodebuild test -project "$root/Frict.xcodeproj" -scheme Frict \
  -destination "id=$udid" -only-testing:FrictTests/EnrollE2ETests \
  -resultBundlePath "$out/e2e.xcresult" CODE_SIGNING_ALLOWED=NO | tee "$out/xcodebuild.log"
grep -q 'Executed 2 tests, with 0 failures' "$out/xcodebuild.log" ||
  { echo "e2e: expected 2 tests run, none skipped" >&2; exit 1; }

expect_log() {
  grep -E "$1.*user_id=$user_id" "$log" ||
    { echo "e2e: frict-server log has no line matching: $1" >&2; cat "$log" >&2; exit 1; }
}
# The app's request reached the enroll endpoint and was refused for its missing attestation.
expect_log 'event=device_request_rejected endpoint=/device/v1/enroll reason=bad_enroll_body'
# With a placeholder chain added, the app's signature verified and only the attestation failed.
expect_log 'event=attestation_rejected endpoint=/device/v1/enroll reason=malformed key=device_key'
status=$("$work/ios-e2e" status http://127.0.0.1:8080 "$api" "$ikey" "$work/secret" "$link")
echo "enroll_status: $status"
[[ $status == waiting ]] || { echo "e2e: enroll_status is $status, want waiting" >&2; exit 1; }
