#!/usr/bin/env bash
# Runs the app's e2e tests in an iOS simulator against a real frict-server,
# built from a frict-server checkout, behind TLS the simulator trusts: an
# enrollment the server refuses (it trusts only Apple's App Attest root), and
# three seeded through the server's own enroll handler under the test root:
# one approves, denies and reports, then removes once Authentik has all three
# results; one is removed while its server is unreachable, then retried; one
# gets pushes, as frict-server's FCM sender builds them, through
# `simctl push`, which the UI test taps. Needs go and Xcode.
#
# Usage: scripts/e2e.sh FRICT_SERVER_DIR SIMULATOR_UDID OUT_DIR
set -euo pipefail
[[ $# -eq 3 ]] || { sed -n '2,9p' "$0"; exit 2; }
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
# Built before anything that expires (activation codes, held logins) exists.
xcodebuild build-for-testing -project "$root/Frict.xcodeproj" -scheme Frict -destination "id=$udid" \
  >"$out/build.log" 2>&1 || { grep -E "error:" "$out/build.log"; exit 1; }

ikey=DIFRICTIOSE2E000000
api=localhost:8443
(umask 077 && head -c 30 /dev/urandom | base64 >"$work/secret")
app_id=$(jq -r .app_id "$root/FrictTests/app-attest-vectors.json")
FRICT_IOS_APP_IDS=$app_id FRICT_LISTEN=127.0.0.1:8080 FRICT_API_HOSTNAME=$api FRICT_CLIENT_ID=$ikey \
  FRICT_CLIENT_SECRET_FILE="$work/secret" FRICT_DB_PATH="$work/frict.db" \
  FRICT_ATTESTATION=emulator FRICT_APP_SIGNING_CERTS="$(printf '0%.0s' {1..64})" \
  "$work/frict-server" 2>"$log" &
pids+=($!)
"$work/ios-e2e" tls "$work" 127.0.0.1:8443 http://127.0.0.1:8080 "$work/frict.db" \
  "$root/FrictTests/app-attest-vectors.json" 2>"$out/tls.log" &
pids+=($!)
for _ in $(seq 60); do
  [[ -s $work/ca.pem ]] && curl -s -o /dev/null --cacert "$work/ca.pem" "https://$api/" && break
  sleep 0.5
done
cp "$work/ca.pem" "$out/"

duo=(http://127.0.0.1:8080 "$api" "$ikey" "$work/secret")
user_of() { sed -n 's/.*user_id=\(DU[A-Z2-7]\{26\}\).*/\1/p' <<<"$1"; }
link=$("$work/ios-e2e" enroll "${duo[@]}" ios-e2e)
echo "activation link: $link"
user_id=$(user_of "$link")
seeded_link=$("$work/ios-e2e" enroll "${duo[@]}" ios-e2e-approve)
echo "seeded activation link: $seeded_link"
seeded=$(user_of "$seeded_link")
pending_link=$("$work/ios-e2e" enroll "${duo[@]}" ios-e2e-pending)
pending_user=$(user_of "$pending_link")
push_link=$("$work/ios-e2e" enroll "${duo[@]}" ios-e2e-push)
push_user=$(user_of "$push_link")
printf '%s\n' "$seeded" "$pending_user" "$push_user" >"$work/seed-user-ids"

"$root/scripts/e2e/logins.sh" "$work/ios-e2e" "$seeded_link" "$seeded" "${duo[@]}" \
  >"$out/auth.log" 2>&1 &
logins=$!
pids+=($logins)

xcrun simctl bootstatus "$udid" -b
xcrun simctl keychain "$udid" add-root-cert "$work/ca.pem"
# Runs TESTS (-only-testing values) as OUT_DIR/NAME.xcresult and requires COUNT of them run.
run_tests() {
  local name=$1 count=$2
  shift 2
  TEST_RUNNER_FRICT_E2E_LINK=$link TEST_RUNNER_FRICT_E2E_SEEDED_LINK=$seeded_link \
    TEST_RUNNER_FRICT_E2E_PENDING_LINK=$pending_link TEST_RUNNER_FRICT_E2E_PUSH_LINK=$push_link \
    xcodebuild test-without-building -project "$root/Frict.xcodeproj" -scheme Frict -destination "id=$udid" \
    "${@/#/-only-testing:}" -resultBundlePath "$out/$name.xcresult" >"$out/$name.log" 2>&1 ||
    { grep -E "error:|Terminating app|Test Case .*failed" "$out/$name.log"; exit 1; }
  grep -q "Executed $count tests\?, with 0 failures" "$out/$name.log" ||
    { echo "e2e: $name: expected $count tests run, none skipped" >&2; exit 1; }
  grep -E "Executed|Test Case .*(passed|failed|skipped)" "$out/$name.log"
}
run_tests e2e 4 FrictTests/EnrollE2ETests FrictTests/ApproveE2ETests/testApproveDenyNotMe \
  FrictTests/PendingRemovalE2ETests FrictTests/PushE2ETests

wait "$logins"
echo "logins: $(tr '\n' ' ' <"$out/auth.log")"
[[ $(cat "$out/auth.log") == $'allow\ndeny\nfraud' ]] ||
  { echo "e2e: Authentik got $(cat "$out/auth.log"), want allow, deny, fraud" >&2; exit 1; }
run_tests e2e-remove 1 FrictTests/ApproveE2ETests/testRemove
after=$("$work/ios-e2e" auth "${duo[@]}" "$seeded")
echo "login after removal: $after"
[[ $after == http_400_40002 ]] || { echo "e2e: login after removal got $after" >&2; exit 1; }
# Removed anyway while unreachable, then retried: gone from the server.
after=$("$work/ios-e2e" auth "${duo[@]}" "$pending_user")
echo "login after retried removal: $after"
[[ $after == http_400_40002 ]] || { echo "e2e: login after retried removal got $after" >&2; exit 1; }

# Pushes. The UI test opens the app, allows notifications and goes to the home
# screen; the app sends its FID; this side then starts a login and pushes it,
# then, once the UI test has approved it, pushes for a user on no account.
fid=e2e-fid-$RANDOM$RANDOM
TEST_RUNNER_FRICT_E2E_FID=$fid run_tests e2e-push 1 FrictUITests/PushUITests &
ui=$!
pids+=($ui)
for _ in $(seq 600); do
  [[ $("$work/ios-e2e" fid "$work/frict.db" "$push_user") == "$fid" ]] && break
  sleep 0.5
done
[[ $("$work/ios-e2e" fid "$work/frict.db" "$push_user") == "$fid" ]] ||
  { echo "e2e: frict-server never got the app's FID" >&2; exit 1; }
echo "frict-server holds the app's FID for $push_user"
sleep 5
"$work/ios-e2e" auth "${duo[@]}" "$push_user" >"$out/push-auth.log" 2>&1 &
push_login=$!
pids+=($push_login)
sleep 2
# Pushes FILE every 15 s while PID runs: one may land while the app is still in
# the foreground, before the UI test goes home to wait for its banner.
push_while() {
  while kill -0 "$1" 2>/dev/null; do
    xcrun simctl push "$udid" app.frict.ios "$2"
    sleep 15
  done
}
"$work/ios-e2e" push-payload "$push_user" app.frict.ios "$out/push-known.apns"
cat "$out/push-known.apns"
xcrun simctl push "$udid" app.frict.ios "$out/push-known.apns"
wait "$push_login"
echo "push login: $(cat "$out/push-auth.log")"
[[ $(cat "$out/push-auth.log") == allow ]] ||
  { echo "e2e: push login got $(cat "$out/push-auth.log"), want allow" >&2; exit 1; }
"$work/ios-e2e" push-payload DUE2EUNKNOWNUSERAAAAAAAAAAAA app.frict.ios "$out/push-unknown.apns"
push_while "$ui" "$out/push-unknown.apns"
wait "$ui"
# The UI test's second tap was this push, which the app ignored.
xcrun simctl spawn "$udid" log show --last 15m --style compact \
  --predicate 'subsystem == "app.frict.ios" AND category == "push"' >"$out/app-push.log"
cat "$out/app-push.log"
grep -q 'push for no single account: ignored' "$out/app-push.log" ||
  { echo "e2e: the app never ignored the unknown user's push" >&2; exit 1; }

expect_log() {
  grep -E "$1" "$log" | grep -F "user_id=${2:-$user_id}" ||
    { echo "e2e: frict-server log has no line matching: $1" >&2; cat "$log" >&2; exit 1; }
}
# The body parsed and the app's signature verified; the chain ends in the test root, not Apple's.
expect_log 'event=attestation_rejected endpoint=/device/v1/enroll reason=untrusted_chain key=app_attest'
cp "$work"/enroll-request-*.json "$out/"
"$work/ios-e2e" verify-app-attest "$root/FrictTests/app-attest-vectors.json" "$work/enroll-request-$user_id.json"
status=$("$work/ios-e2e" status http://127.0.0.1:8080 "$api" "$ikey" "$work/secret" "$link")
echo "enroll_status: $status"
[[ $status == waiting ]] || { echo "e2e: enroll_status is $status, want waiting" >&2; exit 1; }

# Every answer and the removal reached the real server, signed as it verifies.
for answer in 'approved reason=""' 'denied reason=cancel' 'denied reason=not_me'; do
  expect_log "msg=\"challenge answered\" .* status=$answer" "$seeded"
done
expect_log 'msg="device removed"' "$seeded"
expect_log 'msg="device removed"' "$pending_user"
expect_log 'msg="FID updated"' "$push_user"
