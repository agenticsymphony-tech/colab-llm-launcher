#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

COLAB_BIN="${COLAB_BIN:-$HOME/.local/bin/colab}"
KEY="${COLAB_SSH_KEY:-$HOME/.ssh/id_ed25519_colab}"
SESSION="${SESSION:-glm53-own}"
LOCAL_PORT="${LOCAL_PORT:-18100}"
REMOTE_PORT="${REMOTE_PORT:-8090}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-120}"
BG_MODE=0
DAEMON_MODE=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Open a resilient SSH local port-forward from 127.0.0.1:LOCAL_PORT to Colab's
127.0.0.1:REMOTE_PORT, wait for /v1/models (200 OK), and print endpoint info.

Options:
  -s, --session <name>       Colab session name (default: ${SESSION})
  -p, --port <port>          Local port to bind (default: ${LOCAL_PORT})
      --remote-port <port>   Remote server port on VM (default: ${REMOTE_PORT})
      --timeout <seconds>    Max wait for /v1/models 200 OK (default: ${WAIT_TIMEOUT})
      --bg                   Run tunnel in background and return once ready
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--session)
      [[ $# -ge 2 ]] || { echo "[tunnel] Missing value for $1" >&2; exit 2; }
      SESSION="$2"
      shift 2
      ;;
    -p|--port)
      [[ $# -ge 2 ]] || { echo "[tunnel] Missing value for $1" >&2; exit 2; }
      LOCAL_PORT="$2"
      shift 2
      ;;
    --remote-port)
      [[ $# -ge 2 ]] || { echo "[tunnel] Missing value for $1" >&2; exit 2; }
      REMOTE_PORT="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 ]] || { echo "[tunnel] Missing value for $1" >&2; exit 2; }
      WAIT_TIMEOUT="$2"
      shift 2
      ;;
    --bg)
      BG_MODE=1
      shift
      ;;
    --_daemon)
      DAEMON_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[tunnel] Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

validate_port() {
  local p="$1" label="$2"
  if ! [[ "$p" =~ ^[0-9]+$ ]] || (( p < 1 || p > 65535 )); then
    echo "[tunnel] Invalid ${label}: ${p}" >&2
    exit 2
  fi
}

validate_port "$LOCAL_PORT" "local port"
validate_port "$REMOTE_PORT" "remote port"
if ! [[ "$WAIT_TIMEOUT" =~ ^[0-9]+$ ]] || (( WAIT_TIMEOUT < 1 )); then
  echo "[tunnel] Invalid timeout: ${WAIT_TIMEOUT}" >&2
  exit 2
fi

if [[ ! -x "$COLAB_BIN" ]]; then
  echo "[tunnel] Colab CLI not found or not executable: $COLAB_BIN" >&2
  exit 1
fi

ensure_ssh_key() {
  if [[ ! -f "$KEY" ]]; then
    local ssh_dir
    ssh_dir="$(dirname "$KEY")"
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    echo "[tunnel] Generating ed25519 SSH key at $KEY..."
    ssh-keygen -t ed25519 -N "" -f "$KEY" -q
    chmod 600 "$KEY"
  fi
  local key_info
  key_info="$(ssh-keygen -l -f "$KEY" 2>&1 || true)"
  if [[ "$key_info" == *"RSA"* ]]; then
    echo "[tunnel] Error: $KEY is an RSA key, which Colab rejects. Use an ed25519 key." >&2
    exit 1
  fi
}

check_session_active() {
  local status_out rc=0
  status_out="$("$COLAB_BIN" status -s "$SESSION" 2>&1)" || rc=$?
  if (( rc != 0 )); then
    echo "[tunnel] Failed to check session '${SESSION}': ${status_out}" >&2
    return 1
  fi
  if [[ "$status_out" == *"not found"* ]] || ! grep -qF "[${SESSION}]" <<<"$status_out"; then
    echo "[tunnel] Session '${SESSION}' is not active. Run ${SCRIPT_DIR}/launch.sh --session ${SESSION} first." >&2
    return 1
  fi
  return 0
}

PID_FILE="/tmp/glm53-colab-${SESSION}-${LOCAL_PORT}.pid"
LOG_FILE="/tmp/glm53-colab-${SESSION}-${LOCAL_PORT}.log"

kill_pid_tree() {
  local pid="$1"
  [[ -n "$pid" && "$pid" =~ ^[0-9]+$ ]] || return 0
  if kill -0 "$pid" 2>/dev/null; then
    pkill -TERM -P "$pid" 2>/dev/null || true
    kill -TERM "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5; do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$pid" 2>/dev/null; then
      pkill -KILL -P "$pid" 2>/dev/null || true
      kill -KILL "$pid" 2>/dev/null || true
    fi
  fi
}

cleanup_existing_tunnel() {
  local killed=0
  if [[ -f "$PID_FILE" ]]; then
    local old_pid
    old_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
      echo "[tunnel] Stopping previous tunnel (PID ${old_pid}) for ${SESSION}:${LOCAL_PORT}..."
      kill_pid_tree "$old_pid"
      killed=1
    fi
    rm -f "$PID_FILE"
  fi

  local stray_pids
  stray_pids="$(pgrep -f "127\\.0\\.0\\.1:${LOCAL_PORT}:127\\.0\\.0\\.1:.*root@colab" 2>/dev/null || true)"
  if [[ -n "$stray_pids" ]]; then
    while IFS= read -r spid; do
      [[ -n "$spid" ]] || continue
      if ps -p "$spid" -o args= 2>/dev/null | grep -qF -- "-s ${SESSION} "; then
        echo "[tunnel] Stopping stray SSH port-forward (PID ${spid})..."
        kill_pid_tree "$spid"
        killed=1
      fi
    done <<<"$stray_pids"
  fi

  if (( killed == 1 )); then
    # Give Colab's WebSocket proxy a moment to release the previous SSH session.
    sleep 1
  fi

  if ss -ltnH "sport = :${LOCAL_PORT}" 2>/dev/null | grep -q .; then
    echo "[tunnel] Error: local port ${LOCAL_PORT} is already in use by another process:" >&2
    ss -ltnp "sport = :${LOCAL_PORT}" >&2 || true
    exit 1
  fi
}

run_tunnel_loop() {
  local ssh_pid=""
  local stop_requested=0

  _on_exit() {
    stop_requested=1
    if [[ -n "$ssh_pid" ]]; then
      kill_pid_tree "$ssh_pid"
    fi
    rm -f "$PID_FILE"
    exit 0
  }
  trap _on_exit INT TERM

  local sup_pid="${BASHPID:-$$}"
  echo "$sup_pid" > "$PID_FILE"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] [tunnel] Starting tunnel supervisor (PID ${sup_pid}, session=${SESSION}, 127.0.0.1:${LOCAL_PORT} -> 127.0.0.1:${REMOTE_PORT})"

  local attempt_log
  attempt_log="$(mktemp /tmp/glm53-ssh-attempt.XXXXXX)"
  trap 'rm -f "$attempt_log"; _on_exit' INT TERM

  while (( stop_requested == 0 )); do
    : > "$attempt_log"
    ssh -N -T \
      -i "$KEY" \
      -o "ProxyCommand=${COLAB_BIN} ssh --proxy-mode -s ${SESSION} -i ${KEY}" \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o ExitOnForwardFailure=yes \
      -o ServerAliveInterval=20 \
      -o ServerAliveCountMax=6 \
      -L "127.0.0.1:${LOCAL_PORT}:127.0.0.1:${REMOTE_PORT}" \
      root@colab 2>"$attempt_log" &
    ssh_pid=$!

    local rc=0
    wait "$ssh_pid" || rc=$?
    ssh_pid=""

    if [[ -s "$attempt_log" ]]; then
      cat "$attempt_log"
    fi

    if (( stop_requested == 1 )); then
      break
    fi

    if grep -qiE "HTTP 401|HTTP 403|HTTP 404|HTTP 429|Already-active SSH session|SSH session limit|unsupported key type|Authentication failed|Forbidden|Address already in use|cannot listen to port" "$attempt_log"; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] [tunnel] Fatal SSH/Colab handshake error; stopping reconnect loop."
      rm -f "$attempt_log" "$PID_FILE"
      exit 1
    fi

    if ! "$COLAB_BIN" status -s "$SESSION" 2>/dev/null | grep -qF "[${SESSION}]"; then
      echo "[$(date '+%Y-%m-%d %H:%M:%S')] [tunnel] Session '${SESSION}' is no longer active; exiting tunnel."
      rm -f "$attempt_log" "$PID_FILE"
      exit 0
    fi

    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [tunnel] SSH exited (code ${rc}); reconnecting in 3s..."
    sleep 3
  done

  rm -f "$attempt_log" "$PID_FILE"
}

detect_model_id() {
  local json_file="$1"
  python3 - "$json_file" <<'PY'
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        payload = json.load(f)
    if isinstance(payload, dict):
        data = payload.get("data")
        if isinstance(data, list) and data and isinstance(data[0], dict) and data[0].get("id"):
            print(data[0]["id"])
            sys.exit(0)
        models = payload.get("models")
        if isinstance(models, list) and models:
            first = models[0]
            if isinstance(first, dict) and (first.get("id") or first.get("name")):
                print(first.get("id") or first.get("name"))
                sys.exit(0)
            if isinstance(first, str):
                print(first)
                sys.exit(0)
        if payload.get("id"):
            print(payload["id"])
            sys.exit(0)
except Exception:
    pass
print("glm-5.3-flash")
PY
}

wait_for_models() {
  local tunnel_pid="$1"
  local resp_file deadline code
  resp_file="$(mktemp /tmp/glm53-models.XXXXXX)"
  deadline=$(( SECONDS + WAIT_TIMEOUT ))

  echo "[tunnel] Waiting for http://127.0.0.1:${LOCAL_PORT}/v1/models (timeout ${WAIT_TIMEOUT}s)..."
  while (( SECONDS < deadline )); do
    if ! kill -0 "$tunnel_pid" 2>/dev/null; then
      echo "[tunnel] Error: tunnel process (PID ${tunnel_pid}) exited before endpoint became ready." >&2
      echo "[tunnel] Recent log (${LOG_FILE}):" >&2
      tail -n 30 "$LOG_FILE" >&2 || true
      rm -f "$resp_file"
      return 1
    fi

    code="$(curl -sS -o "$resp_file" -w "%{http_code}" --max-time 3 "http://127.0.0.1:${LOCAL_PORT}/v1/models" 2>/dev/null || echo "000")"
    if [[ "$code" == "200" ]]; then
      DETECTED_MODEL_ID="$(detect_model_id "$resp_file")"
      rm -f "$resp_file"
      return 0
    fi
    sleep 1
  done

  echo "[tunnel] Timed out after ${WAIT_TIMEOUT}s waiting for http://127.0.0.1:${LOCAL_PORT}/v1/models (last HTTP status: ${code:-000})." >&2
  echo "[tunnel] Recent log (${LOG_FILE}):" >&2
  tail -n 30 "$LOG_FILE" >&2 || true
  rm -f "$resp_file"
  return 1
}

print_endpoints() {
  local model_id="$1"
  local pid_display="foreground"
  if [[ -f "$PID_FILE" ]]; then
    pid_display="$(cat "$PID_FILE" 2>/dev/null || echo "?")"
  fi
  cat <<EOF

====================================================================
GLM-5.3-Flash Colab Tunnel Ready
====================================================================
Session      : ${SESSION}
Tunnel PID   : ${pid_display} (${PID_FILE})
Tunnel Log   : ${LOG_FILE}
Served Model : ${model_id}

Web UI:
  http://127.0.0.1:${LOCAL_PORT}/

OpenAI-compatible API:
  export OPENAI_BASE_URL="http://127.0.0.1:${LOCAL_PORT}/v1"
  export OPENAI_API_KEY="not-needed"
  curl -s http://127.0.0.1:${LOCAL_PORT}/v1/chat/completions \\
    -H "Content-Type: application/json" \\
    -d '{"model":"${model_id}","messages":[{"role":"user","content":"Merhaba!"}],"max_tokens":128}'

Anthropic / Claude Code:
  export ANTHROPIC_BASE_URL="http://127.0.0.1:${LOCAL_PORT}"
  export ANTHROPIC_AUTH_TOKEN="not-needed"
  export ANTHROPIC_API_KEY="not-needed"
  claude --model "${model_id}"

Stop & Release Colab GPU (stop billing):
  ${SCRIPT_DIR}/stop.sh --session ${SESSION} --port ${LOCAL_PORT}
====================================================================
EOF
}

if (( DAEMON_MODE == 1 )); then
  run_tunnel_loop
  exit 0
fi

ensure_ssh_key
check_session_active
cleanup_existing_tunnel

: > "$LOG_FILE"
DETECTED_MODEL_ID="glm-5.3-flash"

if (( BG_MODE == 1 )); then
  SELF_SCRIPT="${SCRIPT_DIR}/$(basename "${BASH_SOURCE[0]}")"
  if command -v setsid >/dev/null 2>&1; then
    nohup setsid bash "$SELF_SCRIPT" --_daemon \
      --session "$SESSION" \
      --port "$LOCAL_PORT" \
      --remote-port "$REMOTE_PORT" \
      </dev/null >>"$LOG_FILE" 2>&1 &
  else
    nohup bash "$SELF_SCRIPT" --_daemon \
      --session "$SESSION" \
      --port "$LOCAL_PORT" \
      --remote-port "$REMOTE_PORT" \
      </dev/null >>"$LOG_FILE" 2>&1 &
  fi
  TUNNEL_PID=$!
  echo "$TUNNEL_PID" > "$PID_FILE"

  if ! wait_for_models "$TUNNEL_PID"; then
    kill_pid_tree "$TUNNEL_PID"
    rm -f "$PID_FILE"
    exit 1
  fi

  print_endpoints "$DETECTED_MODEL_ID"
  exit 0
fi

# Foreground mode: run tunnel loop in child so we can wait for /v1/models and print endpoints,
# while trapping Ctrl+C / SIGTERM cleanly.
run_tunnel_loop </dev/null >>"$LOG_FILE" 2>&1 &
TUNNEL_PID=$!
echo "$TUNNEL_PID" > "$PID_FILE"

fg_cleanup() {
  echo ""
  echo "[tunnel] Closing foreground tunnel (PID ${TUNNEL_PID})..."
  kill_pid_tree "$TUNNEL_PID"
  rm -f "$PID_FILE"
  exit 0
}
trap fg_cleanup INT TERM

if ! wait_for_models "$TUNNEL_PID"; then
  kill_pid_tree "$TUNNEL_PID"
  rm -f "$PID_FILE"
  exit 1
fi

print_endpoints "$DETECTED_MODEL_ID"
echo "[tunnel] Running in foreground. Press Ctrl+C to close tunnel."
wait "$TUNNEL_PID"
