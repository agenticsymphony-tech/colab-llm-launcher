#!/usr/bin/env bash
# Offline unit tests for tunnel.sh. No Colab, no real SSH: a fake `ssh` on PATH and
# a nonexistent/fake COLAB_BIN are used everywhere.
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export COLAB_BIN="/nonexistent/colab-for-tests"
PASS=0
FAIL=0
WORK="$(mktemp -d /tmp/glm53-test-tunnel.XXXXXX)"
DAEMON_PID=""

cleanup() {
  if [[ -n "$DAEMON_PID" ]] && kill -0 "$DAEMON_PID" 2>/dev/null; then
    kill -TERM "$DAEMON_PID" 2>/dev/null || true
  fi
  rm -rf "$WORK"
  rm -f "/tmp/glm53-colab-${TEST_SESSION:-none}-"*.pid "/tmp/glm53-colab-${TEST_SESSION:-none}-"*.log 2>/dev/null || true
}
trap cleanup EXIT

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $1" >&2; }

run_tunnel() {
  OUT="$(bash ./tunnel.sh "$@" 2>&1 </dev/null)"
  RC=$?
}
assert_rc() {
  if [[ "$RC" == "$1" ]]; then ok "$2"; else fail "$2 (rc=$RC, want $1): $OUT"; fi
}
assert_out_has() {
  if grep -qF -- "$1" <<<"$OUT"; then ok "$2"; else fail "$2 (missing '$1'): $OUT"; fi
}

echo "# --help"
run_tunnel --help
assert_rc 0 "--help exits 0"
assert_out_has "Usage:" "--help prints usage"
assert_out_has "--remote-port" "--help documents --remote-port"
assert_out_has "--timeout" "--help documents --timeout"
run_tunnel -h
assert_rc 0 "-h exits 0"

echo "# unknown / missing arguments"
run_tunnel --bogus
assert_rc 2 "unknown flag exits 2"
assert_out_has "Unknown argument: --bogus" "unknown flag is reported"
run_tunnel positional
assert_rc 2 "stray positional exits 2"
for flag in --session -s --port -p --remote-port --timeout; do
  run_tunnel "$flag"
  assert_rc 2 "$flag without value exits 2"
  assert_out_has "Missing value for $flag" "$flag without value is reported"
done

echo "# value validation (before touching Colab)"
run_tunnel --port abc
assert_rc 2 "non-numeric --port exits 2"
run_tunnel --port 0
assert_rc 2 "--port 0 exits 2"
run_tunnel --port 65536
assert_rc 2 "--port 65536 exits 2"
run_tunnel --remote-port 99999
assert_rc 2 "--remote-port 99999 exits 2"
run_tunnel --timeout 0
assert_rc 2 "--timeout 0 exits 2"
run_tunnel --timeout soon
assert_rc 2 "non-numeric --timeout exits 2"
run_tunnel --port 18100 --remote-port 8090 --timeout 5
assert_rc 1 "valid args with missing Colab CLI exit 1"
assert_out_has "Colab CLI not found" "missing Colab CLI is reported"

echo "# PID / log file naming (static)"
grep -qF 'PID_FILE="/tmp/glm53-colab-${SESSION}-${LOCAL_PORT}.pid"' tunnel.sh \
  && ok "PID file is scoped by session and local port" || fail "PID file naming changed"
grep -qF 'LOG_FILE="/tmp/glm53-colab-${SESSION}-${LOCAL_PORT}.log"' tunnel.sh \
  && ok "log file is scoped by session and local port" || fail "log file naming changed"
grep -qF 'sup_pid="${BASHPID:-$$}"' tunnel.sh \
  && ok "supervisor records BASHPID with \$\$ fallback" || fail "supervisor no longer records BASHPID"

echo "# \$BASHPID differs from \$\$ inside a subshell (why tunnel.sh needs it)"
parent_pid="$(bash -c 'echo $$')"
sub_out="$(bash -c 'echo "$$ $( ( echo "$BASHPID" ) )"')"
sub_dollar="${sub_out%% *}"
sub_bashpid="${sub_out##* }"
if [[ "$sub_dollar" != "$sub_bashpid" && -n "$parent_pid" ]]; then
  ok "\$BASHPID ($sub_bashpid) != \$\$ ($sub_dollar) in a subshell"
else
  fail "\$BASHPID should differ from \$\$ in a subshell ($sub_out)"
fi

echo "# daemon mode writes the supervisor's own PID (fake ssh, fake colab)"
TEST_SESSION="unit-$$-$RANDOM"
TEST_PORT=$((20000 + RANDOM % 20000))
mkdir -p "$WORK/bin"
cat >"$WORK/bin/ssh" <<'EOF'
#!/usr/bin/env bash
exec sleep 60
EOF
cat >"$WORK/colab" <<EOF
#!/usr/bin/env bash
echo "[${TEST_SESSION}] fake session"
EOF
chmod +x "$WORK/bin/ssh" "$WORK/colab"

PID_FILE="/tmp/glm53-colab-${TEST_SESSION}-${TEST_PORT}.pid"
PATH="$WORK/bin:$PATH" COLAB_BIN="$WORK/colab" \
  bash ./tunnel.sh --_daemon --session "$TEST_SESSION" --port "$TEST_PORT" --remote-port 8090 \
  >"$WORK/daemon.log" 2>&1 </dev/null &
DAEMON_PID=$!

for _ in $(seq 1 50); do
  [[ -s "$PID_FILE" ]] && break
  sleep 0.1
done
if [[ -s "$PID_FILE" ]]; then
  ok "PID file created at $PID_FILE"
  if [[ "$(cat "$PID_FILE")" == "$DAEMON_PID" ]]; then
    ok "PID file holds the supervisor PID ($DAEMON_PID)"
  else
    fail "PID file has $(cat "$PID_FILE"), expected supervisor $DAEMON_PID"
  fi
else
  fail "PID file was not created: $(cat "$WORK/daemon.log" 2>/dev/null)"
fi

kill -TERM "$DAEMON_PID" 2>/dev/null || true
wait "$DAEMON_PID" 2>/dev/null || true
DAEMON_PID=""
if [[ ! -e "$PID_FILE" ]]; then ok "PID file removed on SIGTERM"; else fail "PID file left behind after SIGTERM"; fi

echo
echo "test_tunnel.sh: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
