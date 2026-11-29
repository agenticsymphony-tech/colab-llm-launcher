#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
R="${ROOT_DIR}/remote_provision.sh"

expect_fail() {
  local rc=0
  "$R" "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" != "0" ]] || { echo "FAIL remote_provision.sh $* succeeded unexpectedly" >&2; exit 1; }
}

"$R" --help | grep -q "Usage:"
expect_fail auto auto 8090 bad-model auto
expect_fail maya-xs auto 8090 glm53-uncensored auto
expect_fail 4.05 auto 8090 minimax auto
expect_fail maya-l auto 8090 minimax auto
expect_fail maya-xs auto 8090 ling auto
expect_fail auto 12345 8090 glm53-uncensored auto
expect_fail auto auto 99999 glm53-uncensored auto
expect_fail auto auto 8090 glm53-uncensored maybe
echo "test_remote_provision.sh ok"
