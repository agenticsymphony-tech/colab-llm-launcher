#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REMOTE_PROVISION="${SCRIPT_DIR}/remote_provision.sh"
TUNNEL_SCRIPT="${SCRIPT_DIR}/tunnel.sh"
STOP_SCRIPT="${SCRIPT_DIR}/stop.sh"

COLAB_BIN="${COLAB_BIN:-$HOME/.local/bin/colab}"
KEY="${COLAB_SSH_KEY:-$HOME/.ssh/id_ed25519_colab}"

GPU="auto"
MODEL="glm53-uncensored"
QUANT="auto"
CTX="auto"
ABLATION="auto"
LOCAL_PORT="${LOCAL_PORT:-18100}"
REMOTE_PORT="${REMOTE_PORT:-8090}"
SESSION="${SESSION:-glm53-own}"
HIGH_MEM=0
BG_MODE=0

list_models() {
  cat <<'EOF'
Supported Project Maya models for Google Colab (A100 / G4 / L4):

  Model (--model)    Params        Quants (--quant)                      Engine
  -----------------  ------------  ------------------------------------  ---------
  glm53-uncensored   321B (18B)    auto | 2.51 | 3.05 | 4.05 (EXL3)      maya      [default]
  minimax            428B          auto | maya-xs (~87G) | maya-s (114G) maya-mm3
  hy4                220B          auto | maya-xs | maya-s | maya-m | -l maya-hy4
  ling               128B          auto | maya-s (34G) | -m (43G) | -l   maya-ling

Examples:
  ./launch.sh --bg                                          # GLM-5.3-Flash Uncensored (default)
  ./launch.sh --model minimax --quant maya-s --bg           # MiniMax-M3.1-Flash 428B
  ./launch.sh --model minimax --ablation on --bg            # MiniMax-M3.1-Flash (refusal ablation on)
  ./launch.sh --model hy4 --quant maya-m --bg               # Hy4-Flash 220B (multimodal)
  ./launch.sh --model ling --quant maya-l --bg              # Ling-3.2-air 128B (fits in 80GB VRAM)
EOF
}

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Provision and launch large open-weight MoE models (GLM-5.3-Flash Uncensored,
MiniMax-M3.1-Flash, Hy4-Flash, Ling-3.2-air) on a Google Colab GPU VM via
Project Maya, then open a local SSH tunnel for Web UI, OpenAI, and Claude Code.

Options:
  --model <name>                           Model family: glm53-uncensored | minimax | hy4 | ling
                                           (default: ${MODEL})
  --list-models                            List supported models, sizes, and examples
  --gpu <auto|A100|G4|L4>                  GPU preference (default: ${GPU})
  --quant <tier>                           Quant tier (default: ${QUANT}; run --list-models)
  --ctx <auto|32768|65536|131072|262144>   Context length (default: ${CTX})
  --ablation <auto|on|off>                 Runtime refusal ablation for Maya setup (default: ${ABLATION})
  --port <port>                            Local tunnel port (default: ${LOCAL_PORT})
  --remote-port <port>                     Remote server port (default: ${REMOTE_PORT})
  --session <name>                         Colab session name (default: ${SESSION})
  --high-mem                               Request high-RAM shape (A100 only; auto-handled)
  --bg                                     Run local SSH tunnel in background once ready
  -h, --help                               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model|-m)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      MODEL="$2"
      shift 2
      ;;
    --list-models)
      list_models
      exit 0
      ;;
    --gpu)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      GPU="$2"
      shift 2
      ;;
    --quant)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      QUANT="$2"
      shift 2
      ;;
    --ctx)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      CTX="$2"
      shift 2
      ;;
    --ablation)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      ABLATION="$2"
      shift 2
      ;;
    --port|-p)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      LOCAL_PORT="$2"
      shift 2
      ;;
    --remote-port)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      REMOTE_PORT="$2"
      shift 2
      ;;
    --session|-s)
      [[ $# -ge 2 ]] || { echo "[launch] Missing value for $1" >&2; exit 2; }
      SESSION="$2"
      shift 2
      ;;
    --high-mem)
      HIGH_MEM=1
      shift
      ;;
    --bg)
      BG_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[launch] Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${GPU^^}" in
  AUTO) GPU="auto" ;;
  A100|G4|L4) GPU="${GPU^^}" ;;
  *)
    echo "[launch] Invalid --gpu '${GPU}'. Allowed: auto, A100, G4, L4" >&2
    exit 2
    ;;
esac

case "${MODEL,,}" in
  glm53-uncensored|glm53|glm|glm-5.3-flash) MODEL="glm53-uncensored" ;;
  minimax|minimax-m3.1|minimax-m3.1-flash|mm3) MODEL="minimax" ;;
  hy4|hy4-flash) MODEL="hy4" ;;
  ling|ling-3.2-air|ling32) MODEL="ling" ;;
  *)
    echo "[launch] Invalid --model '${MODEL}'. Allowed: glm53-uncensored, minimax, hy4, ling" >&2
    exit 2
    ;;
esac

case "$MODEL" in
  glm53-uncensored)
    case "$QUANT" in
      auto|2.51|3.05|4.05) ;;
      *)
        echo "[launch] Invalid --quant '${QUANT}' for ${MODEL}. Allowed: auto, 2.51, 3.05, 4.05" >&2
        exit 2
        ;;
    esac
    ;;
  minimax)
    QUANT="${QUANT,,}"
    case "$QUANT" in
      auto|maya-xs|maya-s) ;;
      *)
        echo "[launch] Invalid --quant '${QUANT}' for ${MODEL}. Allowed: auto, maya-xs, maya-s" >&2
        exit 2
        ;;
    esac
    ;;
  hy4)
    QUANT="${QUANT,,}"
    case "$QUANT" in
      auto|maya-xs|maya-s|maya-m|maya-l) ;;
      *)
        echo "[launch] Invalid --quant '${QUANT}' for ${MODEL}. Allowed: auto, maya-xs, maya-s, maya-m, maya-l" >&2
        exit 2
        ;;
    esac
    ;;
  ling)
    QUANT="${QUANT,,}"
    case "$QUANT" in
      auto|maya-s|maya-m|maya-l) ;;
      *)
        echo "[launch] Invalid --quant '${QUANT}' for ${MODEL}. Allowed: auto, maya-s, maya-m, maya-l" >&2
        exit 2
        ;;
    esac
    ;;
esac

case "${ABLATION,,}" in
  auto|on|off) ABLATION="${ABLATION,,}" ;;
  *)
    echo "[launch] Invalid --ablation '${ABLATION}'. Allowed: auto, on, off" >&2
    exit 2
    ;;
esac

case "$CTX" in
  auto|32768|65536|131072|262144) ;;
  *)
    echo "[launch] Invalid --ctx '${CTX}'. Allowed: auto, 32768, 65536, 131072, 262144" >&2
    exit 2
    ;;
esac

if ! [[ "$LOCAL_PORT" =~ ^[0-9]+$ ]] || (( LOCAL_PORT < 1 || LOCAL_PORT > 65535 )); then
  echo "[launch] Invalid --port '${LOCAL_PORT}'" >&2
  exit 2
fi
if ! [[ "$REMOTE_PORT" =~ ^[0-9]+$ ]] || (( REMOTE_PORT < 1 || REMOTE_PORT > 65535 )); then
  echo "[launch] Invalid --remote-port '${REMOTE_PORT}'" >&2
  exit 2
fi

if [[ ! -x "$COLAB_BIN" ]]; then
  echo "[launch] Colab CLI not found or not executable: $COLAB_BIN" >&2
  exit 1
fi
if [[ ! -f "$REMOTE_PROVISION" ]]; then
  echo "[launch] Missing provisioning script: $REMOTE_PROVISION" >&2
  exit 1
fi
if [[ ! -x "$TUNNEL_SCRIPT" ]]; then
  echo "[launch] Missing or non-executable tunnel script: $TUNNEL_SCRIPT" >&2
  exit 1
fi

ensure_ssh_key() {
  if [[ ! -f "$KEY" ]]; then
    local ssh_dir
    ssh_dir="$(dirname "$KEY")"
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    echo "[launch] Generating ed25519 SSH key at $KEY..."
    ssh-keygen -t ed25519 -N "" -f "$KEY" -q
    chmod 600 "$KEY"
  fi
  local key_info
  key_info="$(ssh-keygen -l -f "$KEY" 2>&1 || true)"
  if [[ "$key_info" == *"RSA"* ]]; then
    echo "[launch] Error: $KEY is an RSA key, which Colab rejects. Please provide an ed25519 key." >&2
    exit 1
  fi
}

is_hard_stop_error() {
  local out="$1"
  local allow_shape_fallback="${2:-0}"

  if grep -qiE "429|Too Many Requests|rate.?limit|401|Unauthorized|403|Forbidden|not authenticated|invalid_grant|OAuth|credentials|token is invalid|insufficient compute|compute units?.*(0|exhausted|empty)|quota|entitlement" <<<"$out"; then
    return 0
  fi

  if (( allow_shape_fallback == 1 )) && grep -qiE "Backend rejected.*(accelerator|shape|high.?mem)|high.?mem|shape" <<<"$out"; then
    # colab new maps HTTP 400 shape/accelerator rejections to "Backend rejected accelerator ...".
    # Allow one fallback from A100 --high-mem -> standard A100 on shape rejection,
    # but still hard-abort on explicit auth/rate/balance/quota/entitlement errors above.
    return 1
  fi

  if grep -qiE "Backend rejected|HTTP 400" <<<"$out"; then
    return 0
  fi
  return 1
}

try_allocate_once() {
  local gpu="$1"
  local use_high_mem="$2"
  local allow_shape_fallback="$3"
  local -a cmd=("$COLAB_BIN" new -s "$SESSION" --gpu "$gpu")
  local label="$gpu"

  if (( use_high_mem == 1 )); then
    cmd+=(--high-mem)
    label="${gpu} --high-mem"
  fi

  echo "[launch] Requesting new Colab VM (session=${SESSION}, candidate=${label}, retries=0)..."
  local out="" rc=0
  out="$(COLAB_CLI_ASSIGN_RETRIES=0 "${cmd[@]}" 2>&1)" || rc=$?

  if (( rc == 0 )); then
    echo "$out"
    return 0
  fi

  echo "[launch] Allocation failed for ${label} (exit ${rc}):" >&2
  echo "$out" >&2

  if is_hard_stop_error "$out" "$allow_shape_fallback"; then
    echo "[launch] Hard-stopping immediately to protect account (rate-limit/auth/quota/entitlement error)." >&2
    exit 1
  fi

  if grep -qiE "Allocation refused|precondition failed|412" <<<"$out"; then
    "$COLAB_BIN" sessions >&2 || true
  fi

  # Signal 2 when a shape rejection happened on A100 --high-mem so caller can fall back to standard A100.
  if (( allow_shape_fallback == 1 )) && grep -qiE "Backend rejected|shape|400" <<<"$out"; then
    return 2
  fi
  return 1
}

ensure_session() {
  local status_out="" status_rc=0
  status_out="$("$COLAB_BIN" status -s "$SESSION" 2>&1)" || status_rc=$?

  if (( status_rc != 0 )); then
    echo "[launch] Error checking Colab session '${SESSION}': ${status_out}" >&2
    exit 1
  fi

  if [[ "$status_out" != *"not found"* ]] && grep -qF "[${SESSION}]" <<<"$status_out"; then
    echo "[launch] Reusing active Colab session '${SESSION}':"
    echo "[launch]   ${status_out}"
    return 0
  fi

  local rc=0
  case "$GPU" in
    auto)
      if (( HIGH_MEM == 1 )); then
        echo "[launch] --gpu auto: probing A100 (--high-mem -> standard), then G4, then L4."
      fi
      try_allocate_once "A100" 1 1 || rc=$?
      if (( rc == 0 )); then return 0; fi
      if (( rc == 2 )); then
        echo "[launch] High-RAM shape rejected for A100; falling back once to standard A100..."
      else
        echo "[launch] High-RAM allocation failed for A100; falling back once to standard A100..."
      fi
      try_allocate_once "A100" 0 0 && return 0 || true

      try_allocate_once "G4" 0 0 && return 0 || true
      try_allocate_once "L4" 0 0 && return 0 || true
      ;;
    A100)
      if (( HIGH_MEM == 1 )); then
        try_allocate_once "A100" 1 1 || rc=$?
        if (( rc == 0 )); then return 0; fi
        if (( rc == 2 )); then
          echo "[launch] High-RAM shape rejected for A100; falling back once to standard A100..."
        else
          echo "[launch] High-RAM allocation failed for A100; falling back once to standard A100..."
        fi
        try_allocate_once "A100" 0 0 && return 0 || true
      else
        try_allocate_once "A100" 0 0 && return 0 || true
      fi
      ;;
    G4|L4)
      if (( HIGH_MEM == 1 )); then
        echo "[launch] Note: --high-mem is not used for ${GPU}; allocating ${GPU} without --high-mem."
      fi
      try_allocate_once "$GPU" 0 0 && return 0 || true
      ;;
  esac

  echo "[launch] Could not allocate a Colab VM for session '${SESSION}' (no retries attempted)." >&2
  exit 1
}

ensure_ssh_key
ensure_session

echo "[launch] Streaming remote_provision.sh to '${SESSION}' (model=${MODEL}, quant=${QUANT}, ctx=${CTX}, remote_port=${REMOTE_PORT}, ablation=${ABLATION})..."
if ! ssh \
  -i "$KEY" \
  -o "ProxyCommand=${COLAB_BIN} ssh --proxy-mode -s ${SESSION} -i ${KEY}" \
  -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  -o ServerAliveInterval=20 \
  -o ServerAliveCountMax=6 \
  root@colab \
  "bash -s -- '${QUANT}' '${CTX}' '${REMOTE_PORT}' '${MODEL}' '${ABLATION}'" < "$REMOTE_PROVISION"; then
  echo "[launch] Remote provisioning failed on session '${SESSION}'." >&2
  echo "[launch] To stop billing immediately, run: ${STOP_SCRIPT} --session ${SESSION} --port ${LOCAL_PORT}" >&2
  exit 1
fi

echo "[launch] Provisioning succeeded. Starting local SSH tunnel..."
tunnel_args=(--session "$SESSION" --port "$LOCAL_PORT" --remote-port "$REMOTE_PORT")
if (( BG_MODE == 1 )); then
  tunnel_args+=(--bg)
fi

exec "$TUNNEL_SCRIPT" "${tunnel_args[@]}"
