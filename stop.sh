#!/usr/bin/env bash
set -euo pipefail

COLAB_BIN="${COLAB_BIN:-$HOME/.local/bin/colab}"
SESSION="${SESSION:-glm53-own}"
LOCAL_PORT="${LOCAL_PORT:-18100}"
TUNNEL_ONLY=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Stop the local SSH tunnel(s) and terminate the Colab session to stop billing.

Options:
  -s, --session <name>   Colab session name (default: ${SESSION})
  -p, --port <port>      Local tunnel port (default: ${LOCAL_PORT})
      --tunnel-only      Only stop local SSH tunnels; keep the Colab VM running
  -h, --help             Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--session)
      [[ $# -ge 2 ]] || { echo "[stop] Missing value for $1" >&2; exit 2; }
      SESSION="$2"
      shift 2
      ;;
    -p|--port)
      [[ $# -ge 2 ]] || { echo "[stop] Missing value for $1" >&2; exit 2; }
      LOCAL_PORT="$2"
      shift 2
      ;;
    --tunnel-only)
      TUNNEL_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[stop] Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if ! [[ "$LOCAL_PORT" =~ ^[0-9]+$ ]] || (( LOCAL_PORT < 1 || LOCAL_PORT > 65535 )); then
  echo "[stop] Invalid local port: ${LOCAL_PORT}" >&2
  exit 2
fi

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

echo "[stop] Stopping local tunnels for session '${SESSION}'..."
shopt -s nullglob
pid_files=( "/tmp/glm53-colab-${SESSION}-${LOCAL_PORT}.pid" /tmp/glm53-colab-${SESSION}-*.pid )
shopt -u nullglob

declare -A seen_files=()
for pf in "${pid_files[@]}"; do
  [[ -e "$pf" ]] || continue
  [[ -n "${seen_files[$pf]:-}" ]] && continue
  seen_files["$pf"]=1
  pid="$(cat "$pf" 2>/dev/null || true)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    echo "[stop] Killing tunnel PID ${pid} (${pf})..."
    kill_pid_tree "$pid"
  fi
  rm -f "$pf"
done

# Catch any stray SSH port-forward or proxy-mode bridge processes for this session.
while IFS= read -r spid; do
  [[ -n "$spid" ]] || continue
  [[ "$spid" == "$$" || "$spid" == "$PPID" ]] && continue
  if ps -p "$spid" -o args= 2>/dev/null | grep -qE -- "-s ${SESSION}([[:space:]]|$)"; then
    echo "[stop] Killing stray tunnel process PID ${spid}..."
    kill_pid_tree "$spid"
  fi
done < <(pgrep -f "ProxyCommand=.*ssh --proxy-mode -s ${SESSION}([[:space:]]|$)" 2>/dev/null || true)

if (( TUNNEL_ONLY )); then
  echo "[stop] --tunnel-only: leaving Colab session '${SESSION}' running."
  exit 0
fi

if [[ ! -x "$COLAB_BIN" ]]; then
  echo "[stop] Error: Colab CLI not found or not executable: $COLAB_BIN" >&2
  exit 1
fi

echo "[stop] Stopping Colab session '${SESSION}'..."
"$COLAB_BIN" stop -s "$SESSION"

echo "[stop] Verifying active Colab sessions:"
"$COLAB_BIN" sessions

echo "[stop] Verifying Colab CU usage rate:"
"$COLAB_BIN" usage
