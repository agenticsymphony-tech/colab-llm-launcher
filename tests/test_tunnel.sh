#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="${ROOT_DIR}/tunnel.sh"

expect_exit() {
  local want="$1"; shift
  local rc=0
  "$T" "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || { echo "FAIL tunnel.sh $* -> exit $rc (expected $want)" >&2; exit 1; }
}

"$T" --help | grep -q "Usage:"
expect_exit 2 -p 0
expect_exit 2 --port 65536
expect_exit 2 --remote-port abc
expect_exit 2 --timeout 0
expect_exit 2 --session
expect_exit 2 --bogus
rc=0
COLAB_BIN="/nonexistent/colab-cli" "$T" -s test-tunnel-ci >/dev/null 2>&1 || rc=$?
[[ "$rc" == "1" ]] || { echo "FAIL missing COLAB_BIN -> exit $rc" >&2; exit 1; }
echo "test_tunnel.sh ok"
