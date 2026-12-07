#!/usr/bin/env bash
# Regenerates FrictTests/signing-vectors.json and FrictTests/app-attest-vectors.json
# with frict-server's own code, from REF (default origin/main) of a
# frict-server clone. Needs docker; runs Go in golang:1.27.4.
#
# Usage: scripts/gen-vectors.sh FRICT_SERVER_REPO [REF]
set -euo pipefail
[[ $# -ge 1 ]] || { sed -n '2,7p' "$0"; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
server=$1
commit=$(git -C "$server" rev-parse --verify "${2:-origin/main}^{commit}")

src=$(mktemp -d)
trap 'rm -rf "${src:?}"' EXIT
git -C "$server" archive "$commit" | tar -x -C "$src"
for gen in signing-vectors app-attest-vectors; do
  mkdir "$src/cmd/$gen"
  cp "$root/scripts/$gen/main.go" "$src/cmd/$gen/"
  docker run --rm -v "$src":/src -w /src -u "$(id -u):$(id -g)" \
    -e HOME=/tmp -e GOCACHE=/tmp/gocache \
    golang:1.27.4 go run "./cmd/$gen" "$commit" \
    >"$root/FrictTests/$gen.json"
done
