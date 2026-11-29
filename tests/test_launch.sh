#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
L="${ROOT_DIR}/launch.sh"

expect_exit() {
  local want="$1"; shift
  local rc=0
  "$L" "$@" >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || { echo "FAIL launch.sh $* -> exit $rc (expected $want)" >&2; exit 1; }
}

"$L" --help | grep -q "Usage:"
"$L" --list-models | grep -q "glm53-uncensored"
expect_exit 2 --gpu TPU
expect_exit 2 --model unknown-model
expect_exit 2 --model minimax --quant 4.05
expect_exit 2 --ctx 999
expect_exit 2 --ablation maybe
expect_exit 2 --port 0
expect_exit 2 --remote-port 70000
expect_exit 2 --port
expect_exit 2 --bogus-flag
echo "test_launch.sh ok"
