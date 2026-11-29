#!/usr/bin/env bash
# Offline unit tests for stop.sh. COLAB_BIN is a nonexistent path (or a fake script)
# so no real Colab session can ever be stopped.
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export COLAB_BIN="/nonexistent/colab-for-tests"
PASS=0
FAIL=0
SUFFIX="$$-$RANDOM"
SESS_A="unit-stop-a-${SUFFIX}"
SESS_B="unit-stop-b-${SUFFIX}"
PIDS=()

cleanup() {
  local p
  for p in "${PIDS[@]:-}"; do
    [[ -n "$p" ]] && kill -KILL "$p" 2>/dev/null || true
  done
  rm -f "/tmp/glm53-colab-${SESS_A}-"*.pid "/tmp/glm53-colab-${SESS_B}-"*.pid
}
trap cleanup EXIT

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $1" >&2; }

run_stop() {
  OUT="$(bash ./stop.sh "$@" 2>&1 </dev/null)"
  RC=$?
}
assert_rc() {
  if [[ "$RC" == "$1" ]]; then ok "$2"; else fail "$2 (rc=$RC, want $1): $OUT"; fi
}
assert_out_has() {
  if grep -qF -- "$1" <<<"$OUT"; then ok "$2"; else fail "$2 (missing '$1'): $OUT"; fi
}

echo "# --help"
run_stop --help
assert_rc 0 "--help exits 0"
assert_out_has "Usage:" "--help prints usage"
assert_out_has "--session" "--help documents --session"
assert_out_has "--port" "--help documents --port"
run_stop -h
assert_rc 0 "-h exits 0"

echo "# invalid / missing arguments"
run_stop --nope
assert_rc 2 "unknown flag exits 2"
assert_out_has "Unknown argument: --nope" "unknown flag is reported"
run_stop positional
assert_rc 2 "stray positional exits 2"
for flag in --session -s --port -p; do
  run_stop "$flag"
  assert_rc 2 "$flag without value exits 2"
  assert_out_has "Missing value for $flag" "$flag without value is reported"
done

echo "# session-scoped pid-file matching"
sleep 300 & PID_A=$!; PIDS+=("$PID_A")
sleep 300 & PID_B=$!; PIDS+=("$PID_B")
echo "$PID_A" >"/tmp/glm53-colab-${SESS_A}-18100.pid"
echo "$PID_B" >"/tmp/glm53-colab-${SESS_B}-18100.pid"

# Stopping session A must kill A's tunnel, leave B untouched, then fail on the
# missing Colab CLI (exit 1) without contacting Colab.
run_stop --session "$SESS_A" --port 18100
assert_rc 1 "stop with missing Colab CLI exits 1"
assert_out_has "Colab CLI not found" "missing Colab CLI is reported"
sleep 0.5
if kill -0 "$PID_A" 2>/dev/null; then fail "session A tunnel process should be dead"; else ok "session A tunnel process was killed"; fi
if [[ -e "/tmp/glm53-colab-${SESS_A}-18100.pid" ]]; then fail "session A pid file should be removed"; else ok "session A pid file removed"; fi
if kill -0 "$PID_B" 2>/dev/null; then ok "session B tunnel process untouched"; else fail "session B tunnel process was killed by session A stop"; fi
if [[ -e "/tmp/glm53-colab-${SESS_B}-18100.pid" ]]; then ok "session B pid file untouched"; else fail "session B pid file was removed by session A stop"; fi

# A different port of the same session is still cleaned via the session glob.
sleep 300 & PID_A2=$!; PIDS+=("$PID_A2")
echo "$PID_A2" >"/tmp/glm53-colab-${SESS_A}-18222.pid"
run_stop --session "$SESS_A" --port 18100
sleep 0.5
if kill -0 "$PID_A2" 2>/dev/null; then fail "other-port tunnel of same session should be dead"; else ok "other-port tunnel of same session killed"; fi
if kill -0 "$PID_B" 2>/dev/null; then ok "session B still untouched"; else fail "session B killed unexpectedly"; fi

# A stale (dead PID) pid file is removed without error.
echo "999999" >"/tmp/glm53-colab-${SESS_B}-18300.pid"
kill -KILL "$PID_B" 2>/dev/null || true
run_stop --session "$SESS_B" --port 18300
if [[ -e "/tmp/glm53-colab-${SESS_B}-18300.pid" ]]; then fail "stale pid file should be removed"; else ok "stale pid file removed"; fi

echo "# full flow with a fake Colab CLI"
FAKE="$(mktemp /tmp/glm53-test-colab.XXXXXX)"
LOG="$(mktemp /tmp/glm53-test-colab-log.XXXXXX)"
cat >"$FAKE" <<EOS
#!/usr/bin/env bash
echo "\$*" >>"$LOG"
EOS
chmod +x "$FAKE"
COLAB_BIN="$FAKE" run_stop --session "$SESS_A" --port 18100
assert_rc 0 "stop with fake Colab CLI exits 0"
if grep -qxF "stop -s ${SESS_A}" "$LOG"; then ok "colab stop invoked for the right session"; else fail "colab stop not invoked correctly: $(cat "$LOG")"; fi
grep -qxF "sessions" "$LOG" && ok "colab sessions verified" || fail "colab sessions not called"
grep -qxF "usage" "$LOG" && ok "colab usage verified" || fail "colab usage not called"
rm -f "$FAKE" "$LOG"

echo
echo "test_stop.sh: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
