#!/usr/bin/env bash
# Offline unit tests for launch.sh. Never touches Colab: COLAB_BIN always points
# at a nonexistent path so any code path that gets past arg parsing aborts safely.
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

export COLAB_BIN="/nonexistent/colab-for-tests"
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); echo "  ok   - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $1" >&2; }

# run_launch <args...>: sets OUT (stdout+stderr) and RC.
run_launch() {
  OUT="$(bash ./launch.sh "$@" 2>&1 </dev/null)"
  RC=$?
}

assert_rc() {
  local want="$1" name="$2"
  if [[ "$RC" == "$want" ]]; then ok "$name"; else fail "$name (rc=$RC, want $want): $OUT"; fi
}

assert_out_has() {
  local needle="$1" name="$2"
  if grep -qF -- "$needle" <<<"$OUT"; then ok "$name"; else fail "$name (missing '$needle'): $OUT"; fi
}

# --- is_hard_stop_error matrix -------------------------------------------
# Extract the function without executing the launch.sh main body.
# shellcheck disable=SC1090
eval "$(sed -n '/^is_hard_stop_error()/,/^}/p' launch.sh)"

expect_hard() {
  local msg="$1" shape="$2"
  if is_hard_stop_error "$msg" "$shape"; then ok "hard-stop: $msg (shape=$shape)"; else fail "expected hard-stop: $msg (shape=$shape)"; fi
}
expect_soft() {
  local msg="$1" shape="$2"
  if is_hard_stop_error "$msg" "$shape"; then fail "expected soft failure: $msg (shape=$shape)"; else ok "soft: $msg (shape=$shape)"; fi
}

echo "# is_hard_stop_error"
expect_hard "HTTP 429 Too Many Requests" 0
expect_hard "HTTP 429 Too Many Requests" 1
expect_hard "rate limit hit, slow down" 0
expect_hard "HTTP 401 Unauthorized" 0
expect_hard "HTTP 403 Forbidden" 1
expect_hard "invalid_grant: token expired" 0
expect_hard "Error: quota exceeded" 0
expect_hard "Error: quota exceeded" 1
expect_hard "entitlement check failed" 1
expect_hard "insufficient compute units" 0
# Quota wins over a shape rejection even when the fallback is allowed.
expect_hard "Backend rejected accelerator A100 --high-mem: quota exhausted" 1
# Shape rejection is a soft failure only when the fallback is allowed.
expect_soft "Backend rejected accelerator A100 --high-mem" 1
expect_soft "Backend rejected shape high-mem" 1
# Without the fallback, a bare backend rejection / HTTP 400 is a hard stop.
expect_hard "Backend rejected accelerator A100 --high-mem" 0
expect_hard "HTTP 400 invalid request" 0
expect_hard "HTTP 400 invalid request" 1
# Unrelated transient errors stay soft.
expect_soft "connection reset by peer" 0
expect_soft "" 0

# --- CLI surface ------------------------------------------------------------
echo "# --help / --list-models"
run_launch --help
assert_rc 0 "--help exits 0"
assert_out_has "Usage:" "--help prints usage"
assert_out_has "--remote-port" "--help documents --remote-port"
run_launch -h
assert_rc 0 "-h exits 0"
run_launch --list-models
assert_rc 0 "--list-models exits 0"
assert_out_has "glm53-uncensored" "--list-models lists default model"

echo "# unknown / missing arguments"
run_launch --definitely-not-a-flag
assert_rc 2 "unknown flag exits 2"
assert_out_has "Unknown argument: --definitely-not-a-flag" "unknown flag is reported"
run_launch stray-positional
assert_rc 2 "stray positional exits 2"
for flag in --model --gpu --quant --ctx --ablation --port --remote-port --session; do
  run_launch "$flag"
  assert_rc 2 "$flag without value exits 2"
  assert_out_has "Missing value for $flag" "$flag without value is reported"
done

echo "# value validation"
run_launch --gpu H100
assert_rc 2 "invalid --gpu exits 2"
run_launch --model nope
assert_rc 2 "invalid --model exits 2"
run_launch --model minimax --quant 4.05
assert_rc 2 "quant not valid for model exits 2"
run_launch --ctx 1234
assert_rc 2 "invalid --ctx exits 2"
run_launch --ablation maybe
assert_rc 2 "invalid --ablation exits 2"
run_launch --port abc
assert_rc 2 "non-numeric --port exits 2"
run_launch --port 0
assert_rc 2 "--port 0 exits 2"
run_launch --port 65536
assert_rc 2 "--port 65536 exits 2"
run_launch --remote-port 70000
assert_rc 2 "--remote-port 70000 exits 2"

echo "# valid args reach the Colab CLI check (and abort safely)"
run_launch --gpu a100 --model glm --port 18100 --remote-port 8090
assert_rc 1 "valid args with missing Colab CLI exit 1"
assert_out_has "Colab CLI not found" "missing Colab CLI is reported"

echo
echo "test_launch.sh: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
