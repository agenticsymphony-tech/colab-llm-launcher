#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${ROOT_DIR}/stop.sh"

expect_exit() {
  local want="$1"; shift
  local rc=0
  "$S" "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || { echo "FAIL stop.sh $* -> exit $rc (expected $want)" >&2; exit 1; }
}

"$S" --help | grep -q "Usage:"
expect_exit 2 -p
expect_exit 2 --bogus
expect_exit 2 -p 0
expect_exit 2 --port 70000
rc=0
COLAB_BIN="/nonexistent/colab-cli" "$S" --session "ci-isolated-$$" --port 59999 >/dev/null 2>&1 || rc=$?
[[ "$rc" == "1" ]] || { echo "FAIL missing COLAB_BIN -> exit $rc" >&2; exit 1; }
echo "test_stop.sh ok"
