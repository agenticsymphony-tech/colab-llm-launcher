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

# --tunnel-only: kills mock tunnel from PID file, never invokes COLAB_BIN.
"$S" --help | grep -q -- "--tunnel-only"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
MOCK_COLAB="${TMP_DIR}/colab"
COLAB_LOG="${TMP_DIR}/colab.log"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\n' "$COLAB_LOG" > "$MOCK_COLAB"
chmod +x "$MOCK_COLAB"
TSESSION="ci-tunnel-only-$$"
sleep 300 &
mock_pid=$!
PID_FILE="/tmp/glm53-colab-${TSESSION}-59998.pid"
echo "$mock_pid" > "$PID_FILE"
rc=0
COLAB_BIN="$MOCK_COLAB" "$S" --tunnel-only -s "$TSESSION" -p 59998 >/dev/null 2>&1 || rc=$?
wait "$mock_pid" 2>/dev/null || true
[[ "$rc" == "0" ]] || { echo "FAIL --tunnel-only -> exit $rc" >&2; exit 1; }
if kill -0 "$mock_pid" 2>/dev/null; then
  kill -KILL "$mock_pid" 2>/dev/null || true
  echo "FAIL --tunnel-only did not kill mock tunnel" >&2; exit 1
fi
[[ ! -e "$PID_FILE" ]] || { rm -f "$PID_FILE"; echo "FAIL --tunnel-only left PID file" >&2; exit 1; }
[[ ! -e "$COLAB_LOG" ]] || { echo "FAIL --tunnel-only invoked COLAB_BIN" >&2; exit 1; }
rc=0
COLAB_BIN="/nonexistent/colab-cli" "$S" -s "$TSESSION" --tunnel-only --port 59998 >/dev/null 2>&1 || rc=$?
[[ "$rc" == "0" ]] || { echo "FAIL --tunnel-only missing COLAB_BIN -> exit $rc" >&2; exit 1; }
echo "test_stop.sh ok"
