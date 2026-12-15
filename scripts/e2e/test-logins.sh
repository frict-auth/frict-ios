#!/usr/bin/env bash
# Runs logins.sh against a fake ios-e2e whose user enrolls only after 1000 status polls, with sleep
# stubbed out: every login must reach the enrolled user.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
mkdir "$work/bin"
printf '#!/bin/sh\n' >"$work/bin/sleep"
cat >"$work/ios-e2e" <<'FAKE'
#!/usr/bin/env bash
# ios-e2e status|auth API_URL API_HOSTNAME IKEY SECRET_FILE LINK|USER_ID
set -euo pipefail
dir=$(dirname "$0")
[[ $# -eq 6 && $2 == http://api && $3 == api:443 && $4 == DIKEY && $5 == secret ]] || exit 9
polls=$(wc -l <"$dir/polls")
case $1:$6 in
  status:link) echo poll >>"$dir/polls"; ((polls >= 1000)) && echo success || echo waiting ;;
  auth:DUUSER) ((polls > 1000)) && echo allow || echo http_400_40002 ;;
  *) exit 9 ;;
esac
FAKE
chmod +x "$work/bin/sleep" "$work/ios-e2e"
: >"$work/polls"

got=$(PATH="$work/bin:$PATH" "$here/logins.sh" "$work/ios-e2e" link DUUSER http://api api:443 DIKEY secret)
polls=$(($(wc -l <"$work/polls")))
[[ $got == $'allow\nallow\nallow' ]] ||
  { echo "test-logins: got $(tr '\n' ' ' <<<"$got")after $polls polls, want allow ×3" >&2; exit 1; }
echo "test-logins: three logins after $polls polls"
