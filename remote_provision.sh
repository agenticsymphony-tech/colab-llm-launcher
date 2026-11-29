#!/usr/bin/env bash
# remote_provision.sh — Original multi-model remote setup & launch script for Project Maya
# on Google Colab NVIDIA GPUs (A100 40GB/80GB sm_80, L4 24GB sm_89, G4 96GB sm_120).
#
# Supported models:
#   glm53-uncensored  GLM-5.3-Flash Uncensored (321B, MikeRoz EXL3: 2.51 | 3.05 | 4.05) [default]
#   minimax           MiniMax-M3.1-Flash (428B, Maya GGUF: maya-xs | maya-s)
#   hy4               Hy4-Flash (220B, Maya GGUF: maya-xs | maya-s | maya-m | maya-l)
#   ling              Ling-3.2-air (128B, Maya GGUF: maya-s | maya-m | maya-l)
#
# Usage:
#   remote_provision.sh [QUANT_TIER=auto] [CTX=auto] [REMOTE_PORT=8090] [MODEL_FAMILY=glm53-uncensored] [ABLATION=auto]

set -euo pipefail

export PATH="/usr/local/cuda/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
export HF_XET_HIGH_PERFORMANCE=1
export DEBIAN_FRONTEND=noninteractive
export PYTHONUNBUFFERED=1

MAYA_DIR="/content/project-maya"
MAYA_REPO="https://github.com/mw00/project-maya.git"
LLAMA_CPP_COMMIT="3cf03257f219afbe7334045ff7c6a06ac68c627d"
MODELS_ROOT="/content/models"
CONFIG_PATH="/content/maya-glm53-own.json"
ENGINE_LOG_PATH="/content/maya-glm53-own.log"
SERVER_LOG_PATH="/content/maya-server.log"
SERVER_PID_PATH="/content/maya-server.pid"

log()  { printf '[provision] %s\n' "$*"; }
warn() { printf '[provision][WARN] %s\n' "$*" >&2; }
die()  { printf '[provision][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: remote_provision.sh [QUANT_TIER=auto] [CTX=auto] [REMOTE_PORT=8090] [MODEL_FAMILY=glm53-uncensored] [ABLATION=auto]

Arguments (positional, optional):
  QUANT_TIER    auto or model-specific tier:
                  glm53-uncensored : auto | 2.51 | 3.05 | 4.05
                  minimax          : auto | maya-xs | maya-s
                  hy4              : auto | maya-xs | maya-s | maya-m | maya-l
                  ling             : auto | maya-s | maya-m | maya-l
  CTX           auto | 32768 | 65536 | 131072 | 262144  (default: auto)
  REMOTE_PORT   1..65535                                (default: 8090)
  MODEL_FAMILY  glm53-uncensored | minimax | hy4 | ling (default: glm53-uncensored)
  ABLATION      auto | on | off                         (default: auto; used by Maya setup)
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

QUANT_TIER="${1:-auto}"
CTX="${2:-auto}"
REMOTE_PORT="${3:-8090}"
SERVER_PID_PATH="/content/maya-server-${REMOTE_PORT}.pid"
MODEL_FAMILY_RAW="${4:-glm53-uncensored}"
ABLATION="${5:-auto}"

case "${MODEL_FAMILY_RAW,,}" in
  glm53-uncensored|glm53|glm|glm-5.3-flash) MODEL_FAMILY="glm53-uncensored" ;;
  minimax|minimax-m3.1|minimax-m3.1-flash|mm3) MODEL_FAMILY="minimax" ;;
  hy4|hy4-flash) MODEL_FAMILY="hy4" ;;
  ling|ling-3.2-air|ling32) MODEL_FAMILY="ling" ;;
  *) die "Invalid MODEL_FAMILY '${MODEL_FAMILY_RAW}' (expected: glm53-uncensored|minimax|hy4|ling)" ;;
esac

case "${MODEL_FAMILY}" in
  glm53-uncensored)
    case "${QUANT_TIER}" in
      auto|2.51|3.05|4.05) ;;
      *) die "Invalid QUANT_TIER '${QUANT_TIER}' for ${MODEL_FAMILY} (expected: auto|2.51|3.05|4.05)" ;;
    esac
    ;;
  minimax)
    QUANT_TIER="${QUANT_TIER,,}"
    case "${QUANT_TIER}" in
      auto|maya-xs|maya-s) ;;
      *) die "Invalid QUANT_TIER '${QUANT_TIER}' for ${MODEL_FAMILY} (expected: auto|maya-xs|maya-s)" ;;
    esac
    ;;
  hy4)
    QUANT_TIER="${QUANT_TIER,,}"
    case "${QUANT_TIER}" in
      auto|maya-xs|maya-s|maya-m|maya-l) ;;
      *) die "Invalid QUANT_TIER '${QUANT_TIER}' for ${MODEL_FAMILY} (expected: auto|maya-xs|maya-s|maya-m|maya-l)" ;;
    esac
    ;;
  ling)
    QUANT_TIER="${QUANT_TIER,,}"
    case "${QUANT_TIER}" in
      auto|maya-s|maya-m|maya-l) ;;
      *) die "Invalid QUANT_TIER '${QUANT_TIER}' for ${MODEL_FAMILY} (expected: auto|maya-s|maya-m|maya-l)" ;;
    esac
    ;;
esac

case "${CTX}" in
  auto|32768|65536|131072|262144) ;;
  *) die "Invalid CTX '${CTX}' (expected: auto|32768|65536|131072|262144)" ;;
esac

case "${ABLATION,,}" in
  auto|on|off) ABLATION="${ABLATION,,}" ;;
  *) die "Invalid ABLATION '${ABLATION}' (expected: auto|on|off)" ;;
esac

if ! [[ "${REMOTE_PORT}" =~ ^[0-9]+$ ]] || (( REMOTE_PORT < 1 || REMOTE_PORT > 65535 )); then
  die "Invalid REMOTE_PORT '${REMOTE_PORT}' (expected integer 1..65535)"
fi

# ---------------------------------------------------------------------------
# 1. Live GPU / RAM / CPU / Disk Inspection
# ---------------------------------------------------------------------------
inspect_hardware() {
  command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi not found; NVIDIA GPU driver is required"

  local raw_cc
  raw_cc="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader | tr -d ' \r' | grep -E '^[0-9]+\.[0-9]+$' || true)"
  [[ -n "${raw_cc}" ]] || die "Could not detect GPU compute_cap via nvidia-smi"

  CUDA_ARCH="$(printf '%s\n' "${raw_cc}" | tr -d '.' | sort -un | paste -sd';' -)"
  PRIMARY_ARCH="${CUDA_ARCH%%;*}"
  if ! [[ "${PRIMARY_ARCH}" =~ ^[0-9]+$ ]] || (( PRIMARY_ARCH < 60 )); then
    die "Unsupported GPU compute_cap (${CUDA_ARCH}); Project Maya requires >= sm_60 (sm_80+ recommended)"
  fi

  GPU_NAME="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  GPU_COUNT="$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l | tr -d ' ')"
  GPU_IDS_JSON="$(nvidia-smi --query-gpu=index --format=csv,noheader | tr -d ' \r' | paste -sd, -)"

  VRAM_MIB=0
  MIN_GPU_VRAM_MIB=0
  local m
  while IFS= read -r m; do
    m="${m%%.*}"
    [[ -n "${m}" ]] || continue
    VRAM_MIB=$((VRAM_MIB + m))
    if (( MIN_GPU_VRAM_MIB == 0 || m < MIN_GPU_VRAM_MIB )); then
      MIN_GPU_VRAM_MIB="${m}"
    fi
  done < <(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | tr -d ' \r')
  (( VRAM_MIB > 0 )) || die "Failed to read GPU VRAM from nvidia-smi"

  RAM_TOTAL_MIB="$(free -m | awk '/^Mem:/ {print $2}')"
  RAM_AVAIL_MIB="$(free -m | awk '/^Mem:/ {print $7}')"
  CPU_CORES="$(nproc)"
  mkdir -p /content
  DISK_AVAIL_MIB="$(df -Pm /content | awk 'NR==2 {print $4}')"

  log "Hardware: ${GPU_COUNT}x ${GPU_NAME} | VRAM=${VRAM_MIB} MiB (min_gpu=${MIN_GPU_VRAM_MIB} MiB) | compute_cap arch=${CUDA_ARCH}"
  log "Host: RAM total=${RAM_TOTAL_MIB} MiB, avail=${RAM_AVAIL_MIB} MiB | CPU=${CPU_CORES} cores | /content free=${DISK_AVAIL_MIB} MiB"
}

# ---------------------------------------------------------------------------
# 2. Minimal Build & Python Dependencies
# ---------------------------------------------------------------------------
cmake_version_ok() {
  command -v cmake >/dev/null 2>&1 || return 1
  local ver major minor
  ver="$(cmake --version | awk 'NR==1 {print $3}')"
  major="${ver%%.*}"
  minor="${ver#*.}"; minor="${minor%%.*}"
  [[ "${major}" =~ ^[0-9]+$ && "${minor}" =~ ^[0-9]+$ ]] || return 1
  (( major > 3 || (major == 3 && minor >= 24) ))
}

pip_install_pkgs() {
  local extra=()
  if python3 -m pip install --help 2>/dev/null | grep -q -- '--break-system-packages'; then
    extra+=(--break-system-packages)
  fi
  python3 -m pip install --quiet --disable-pip-version-check "${extra[@]}" "$@"
}

install_dependencies() {
  local apt_needed=()
  command -v ninja >/dev/null 2>&1 || apt_needed+=(ninja-build)
  command -v cmake >/dev/null 2>&1 || apt_needed+=(cmake)
  command -v g++   >/dev/null 2>&1 || apt_needed+=(build-essential)
  command -v curl  >/dev/null 2>&1 || apt_needed+=(curl)
  command -v git   >/dev/null 2>&1 || apt_needed+=(git)
  command -v unzip >/dev/null 2>&1 || apt_needed+=(unzip)

  if (( ${#apt_needed[@]} > 0 )); then
    log "Installing missing system packages: ${apt_needed[*]}"
    apt-get update -qq
    apt-get install -y --no-install-recommends "${apt_needed[@]}"
  fi

  local py_missing
  py_missing="$(python3 - <<'PY'
import importlib.util

checks = [
    ("numpy", "numpy"),
    ("jinja2", "jinja2"),
    ("regex", "regex"),
    ("yaml", "pyyaml"),
    ("tqdm", "tqdm"),
    ("requests", "requests"),
    ("PIL", "pillow"),
    ("psutil", "psutil"),
    ("jsonschema", "jsonschema>=4.18,<5"),
    ("huggingface_hub", "huggingface_hub"),
]
missing = [pkg for mod, pkg in checks if importlib.util.find_spec(mod) is None]
print(" ".join(missing))
PY
)"
  if [[ -n "${py_missing}" ]]; then
    log "Installing missing Python packages: ${py_missing}"
    # shellcheck disable=SC2086
    pip_install_pkgs ${py_missing}
  fi

  # Enable hf_xet accelerator when available so HF_XET_HIGH_PERFORMANCE=1 takes effect
  if ! python3 -c 'import hf_xet' >/dev/null 2>&1; then
    pip_install_pkgs hf_xet >/dev/null 2>&1 || warn "hf_xet wheel unavailable; continuing with standard huggingface_hub transfer"
  fi

  # CMakeLists.txt requires CMake >= 3.24 (Ubuntu 22.04 apt ships 3.22)
  if ! cmake_version_ok; then
    log "Upgrading CMake >= 3.24 and Ninja via pip"
    pip_install_pkgs --upgrade cmake ninja
    hash -r
    cmake_version_ok || die "CMake >= 3.24 is required (found: $(cmake --version | head -n1))"
  fi

  log "Toolchain: $(cmake --version | head -n1) | ninja $(ninja --version) | $(g++ --version | head -n1)"
}

# ---------------------------------------------------------------------------
# 3. Clone & Build mw00/project-maya (Target: maya)
# ---------------------------------------------------------------------------
prepare_and_build_maya() {
  if [[ ! -f "${MAYA_DIR}/CMakeLists.txt" ]]; then
    log "Cloning ${MAYA_REPO} into ${MAYA_DIR}"
    rm -rf "${MAYA_DIR}"
    git clone --depth 1 "${MAYA_REPO}" "${MAYA_DIR}"
  else
    log "Reusing cached Project Maya repo at ${MAYA_DIR}"
  fi

  local llama_dir="${MAYA_DIR}/third_party/llama.cpp"
  if [[ ! -f "${llama_dir}/ggml/CMakeLists.txt" || ! -d "${llama_dir}/gguf-py" ]]; then
    log "Fetching pinned llama.cpp (${LLAMA_CPP_COMMIT:0:10}) for ggml/mmq build"
    local zip_path="/tmp/llama.cpp-${LLAMA_CPP_COMMIT:0:10}.zip"
    local unpack_dir="${MAYA_DIR}/third_party/_unpack"
    rm -rf "${unpack_dir}" "${llama_dir}" "${zip_path}"
    mkdir -p "${unpack_dir}"
    curl -fL --retry 5 --retry-delay 2 -o "${zip_path}" \
      "https://github.com/ggml-org/llama.cpp/archive/${LLAMA_CPP_COMMIT}.zip"
    unzip -q "${zip_path}" -d "${unpack_dir}"
    mv "${unpack_dir}/llama.cpp-${LLAMA_CPP_COMMIT}" "${llama_dir}"
    rm -rf "${unpack_dir}" "${zip_path}"
  else
    log "Reusing cached llama.cpp at ${llama_dir}"
  fi

  local build_dir="${MAYA_DIR}/build"
  local maya_bin="${build_dir}/maya"
  local arch_stamp="${build_dir}/.maya_cuda_arch"
  local cached_arch=""

  if [[ -f "${arch_stamp}" ]]; then
    cached_arch="$(tr -d ' \r\n' < "${arch_stamp}")"
  elif [[ -f "${build_dir}/CMakeCache.txt" ]]; then
    cached_arch="$(awk -F= '/^CMAKE_CUDA_ARCHITECTURES:STRING=/{print $2; exit}' "${build_dir}/CMakeCache.txt" | tr -d ' \r\n')"
  fi

  if [[ -x "${maya_bin}" && "${cached_arch}" == "${CUDA_ARCH}" ]]; then
    log "Reusing existing Maya binary for sm_${CUDA_ARCH}: ${maya_bin}"
    return 0
  fi

  local nvcc_bin cuda_root
  nvcc_bin="$(command -v nvcc || true)"
  [[ -n "${nvcc_bin}" ]] || die "nvcc not found in PATH=${PATH}"
  cuda_root="$(dirname "$(dirname "$(readlink -f "${nvcc_bin}")")")"
  log "Using CUDA compiler: ${nvcc_bin} (root=${cuda_root})"

  if [[ -d "${build_dir}" && -n "${cached_arch}" && "${cached_arch}" != "${CUDA_ARCH}" ]]; then
    log "CUDA architecture changed (${cached_arch} -> ${CUDA_ARCH}); cleaning ${build_dir}"
    rm -rf "${build_dir}"
  fi

  # nvcc uses ~2-4 GB RAM per parallel translation unit on large CUDA kernels
  local max_ram_jobs build_jobs
  max_ram_jobs=$(( RAM_TOTAL_MIB / 4096 ))
  (( max_ram_jobs < 2 )) && max_ram_jobs=2
  build_jobs="${CPU_CORES}"
  (( build_jobs > max_ram_jobs )) && build_jobs="${max_ram_jobs}"
  (( build_jobs < 1 )) && build_jobs=1

  local cmake_args=(
    -G Ninja
    -S "${MAYA_DIR}"
    -B "${build_dir}"
    -DCMAKE_BUILD_TYPE=Release
    -DMAYA_ENABLE_CUDA=ON
    -DCMAKE_CUDA_ARCHITECTURES="${CUDA_ARCH}"
    -DMAYA_NATIVE_EXPERTS=ON
    -DMAYA_BUILD_TESTS=OFF
    -DCMAKE_CUDA_COMPILER="${nvcc_bin}"
    -DMAYA_GGML_DIR="${llama_dir}"
  )
  if [[ "${cuda_root}" != "/usr" ]]; then
    cmake_args+=(-DCUDAToolkit_ROOT="${cuda_root}")
  fi

  log "Configuring & building target 'maya' for CMAKE_CUDA_ARCHITECTURES=${CUDA_ARCH} (-j ${build_jobs})"
  cmake "${cmake_args[@]}"
  cmake --build "${build_dir}" --target maya -j "${build_jobs}"
  [[ -x "${maya_bin}" ]] || die "Build finished but ${maya_bin} is missing"
  printf '%s\n' "${CUDA_ARCH}" > "${arch_stamp}"
  log "Compiled ${maya_bin} successfully"
}

# ---------------------------------------------------------------------------
# 4. Quant Tier, Context, and Safe Resource Tuning
# ---------------------------------------------------------------------------
quant_repo_for() {
  case "$1" in
    2.51) echo "MikeRoz/GLM-5.3-Flash-Uncensored-2.51bpw-h6-exl3" ;;
    3.05) echo "MikeRoz/GLM-5.3-Flash-Uncensored-3.05bpw-h6-exl3" ;;
    4.05) echo "MikeRoz/GLM-5.3-Flash-Uncensored-4.05bpw-h6-exl3" ;;
    *) die "Unknown quant tier: $1" ;;
  esac
}

quant_size_mib_for() {
  # Measured Hugging Face total repo sizes in MiB (100478 / 120350 / 157503 MiB)
  case "$1" in
    2.51) echo 100478 ;;
    3.05) echo 120350 ;;
    4.05) echo 157503 ;;
    *) die "Unknown quant tier: $1" ;;
  esac
}

quant_dir_for() {
  echo "${MODELS_ROOT}/GLM-5.3-Flash-Uncensored-${1}bpw-h6-exl3"
}

tier_cached_or_fits_disk() {
  local tier="$1"
  local size_mib="$2"
  local margin_mib="$3"
  local dir
  dir="$(quant_dir_for "${tier}")"
  if [[ -d "${dir}" ]] && verify_exl3_dir "${dir}" >/dev/null 2>&1; then
    return 0
  fi
  (( DISK_AVAIL_MIB >= size_mib + margin_mib ))
}

select_tuning() {
  local mem_total_mib=$((VRAM_MIB + RAM_TOTAL_MIB))
  local mem_80_mib=$((mem_total_mib * 80 / 100))
  # Overhead on /content: ~3.5 GiB for maya-exl3.gguf + pack/dense.bin + safety margin
  local pack_margin_mib=8192

  if [[ "${QUANT_TIER}" == "auto" ]]; then
    if (( MIN_GPU_VRAM_MIB >= 90000 )) && (( 157503 <= mem_80_mib )) && tier_cached_or_fits_disk "4.05" 157503 "${pack_margin_mib}"; then
      SELECTED_QUANT="4.05"
    elif (( MIN_GPU_VRAM_MIB >= 78000 )) && (( 120350 <= mem_80_mib )) && tier_cached_or_fits_disk "3.05" 120350 "${pack_margin_mib}"; then
      SELECTED_QUANT="3.05"
    else
      SELECTED_QUANT="2.51"
    fi
  else
    SELECTED_QUANT="${QUANT_TIER}"
  fi

  HF_REPO="$(quant_repo_for "${SELECTED_QUANT}")"
  MODEL_SIZE_MIB="$(quant_size_mib_for "${SELECTED_QUANT}")"
  MODEL_DIR="$(quant_dir_for "${SELECTED_QUANT}")"
  PACK_DIR="${MODEL_DIR}/pack"

  # Context auto-selection: 131072 on >=80GB VRAM, 65536 on 40GB, 32768 on 24GB
  if [[ "${CTX}" == "auto" ]]; then
    if (( VRAM_MIB >= 78000 )); then
      SELECTED_CTX=131072
    elif (( VRAM_MIB >= 38000 )); then
      SELECTED_CTX=65536
    else
      SELECTED_CTX=32768
    fi
  else
    SELECTED_CTX="${CTX}"
  fi

  # Safe VRAM reserve: 512 MiB on <=80GB GPUs (81920 MiB A100 80GB), 768 MiB on >80GB (G4 96GB)
  if (( MIN_GPU_VRAM_MIB <= 81920 )); then
    VRAM_RESERVE_MIB=512
  else
    VRAM_RESERVE_MIB=768
  fi

  # Never pass --glm-ram-resident if weights exceed 80% of (VRAM + RAM) OR if free RAM lacks headroom
  # for dense/KV/pinned staging/OS buffers (prevents Linux OOM kills on 24GB L4 or 40GB standard-RAM VMs).
  local est_vram_experts_mib=0
  if (( VRAM_MIB > 10240 )); then
    est_vram_experts_mib=$((VRAM_MIB - 10240))
  fi
  local est_ram_experts_mib=0
  if (( MODEL_SIZE_MIB > est_vram_experts_mib )); then
    est_ram_experts_mib=$((MODEL_SIZE_MIB - est_vram_experts_mib))
  fi

  USE_RAM_RESIDENT=0
  if (( MODEL_SIZE_MIB <= mem_80_mib )) && (( RAM_AVAIL_MIB >= est_ram_experts_mib + 16384 )); then
    USE_RAM_RESIDENT=1
  fi

  # Verified Maya GLM-5.3-Flash flags:
  # - KV cache: Glm5Model (--glm-pack) only supports `int8` (MAYA_GLM_KV_INT8=1) or `fp16` (k8v4 is Qwen-path only).
  #   `--kv int8` + `--kv-streaming on` keeps latent KV in pinned RAM with a 32K window in VRAM.
  # - MAYA_GLM_DSA_GRAPHS: belongs to 744B GLM-5.3 (GlmDsa) and defaults off; Flash uses MAYA_GLM_KDA_GRAPH (already ON by default on NVIDIA with auto-fallback).
  # - DFlash2 (--dflash): bypassed on single-GPU Colab because it takes ~1.5 GiB VRAM, disables KDA graphs, and requires 5-20m speed calibration to avoid slowing RAM-tiered decode; native MTP (layer 45) is packed automatically.
  KV_FORMAT="int8"
  if (( SELECTED_CTX <= 32768 )); then
    THINKING_BUDGET=8192
  else
    THINKING_BUDGET=32768
  fi

  log "Tuning: quant=${SELECTED_QUANT} (${HF_REPO}, ~${MODEL_SIZE_MIB} MiB) | ctx=${SELECTED_CTX} | kv=${KV_FORMAT} + kv-streaming=on"
  log "Tuning: vram-reserve-mib=${VRAM_RESERVE_MIB} | glm-ram-resident=${USE_RAM_RESIDENT} (80%_cap=${mem_80_mib} MiB) | dflash=off | dsa_graphs=unset(KDA_GRAPH=default_on)"
}

# ---------------------------------------------------------------------------
# 5. Disk Check, Model Download, and EXL3 Pack
# ---------------------------------------------------------------------------
verify_exl3_dir() {
  local target_dir="${1:-${MODEL_DIR}}"
  python3 - "${target_dir}" <<'PY'
import json
import pathlib
import struct
import sys

d = pathlib.Path(sys.argv[1])
for req in ("config.json", "model.safetensors.index.json", "tokenizer.json", "tokenizer_config.json"):
    if not (d / req).is_file():
        print(f"missing {req}")
        sys.exit(1)

idx = json.loads((d / "model.safetensors.index.json").read_text(encoding="utf-8-sig"))
shards = sorted(set(idx["weight_map"].values()))
if not shards:
    print("empty weight_map")
    sys.exit(1)

for name in shards:
    p = d / name
    if not p.is_file():
        print(f"missing shard {name}")
        sys.exit(1)
    with p.open("rb") as f:
        hdr_len = struct.unpack("<Q", f.read(8))[0]
        hdr = json.loads(f.read(hdr_len))
    need = 8 + hdr_len + max((v["data_offsets"][1] for k, v in hdr.items() if k != "__metadata__"), default=0)
    have = p.stat().st_size
    if have < need:
        print(f"incomplete shard {name}: {have} < {need}")
        sys.exit(1)
PY
}

download_and_pack_model() {
  mkdir -p "${MODELS_ROOT}"

  if [[ -d "${MODEL_DIR}" ]] && verify_exl3_dir >/dev/null 2>&1; then
    log "Verified complete EXL3 weights already present at ${MODEL_DIR}"
  else
    local need_mib=$((MODEL_SIZE_MIB + 6144))
    if (( DISK_AVAIL_MIB < need_mib )); then
      die "Insufficient /content disk for ${HF_REPO}: need >= ${need_mib} MiB (weights ${MODEL_SIZE_MIB} MiB + pack margin), available=${DISK_AVAIL_MIB} MiB"
    fi
    log "Downloading ${HF_REPO} into ${MODEL_DIR} (HF_XET_HIGH_PERFORMANCE=${HF_XET_HIGH_PERFORMANCE})"
    python3 - "${HF_REPO}" "${MODEL_DIR}" <<'PY'
import sys
from huggingface_hub import snapshot_download

repo_id, local_dir = sys.argv[1], sys.argv[2]
snapshot_download(
    repo_id=repo_id,
    local_dir=local_dir,
    max_workers=8,
)
PY
    # Clean Hugging Face local_dir staging metadata so pack gets maximum disk headroom
    rm -rf "${MODEL_DIR}/.cache"
    local err
    if ! err="$(verify_exl3_dir 2>&1)"; then
      die "Downloaded EXL3 model failed verification (${err})"
    fi
  fi

  local pack_ok=1
  for f in index.txt dense.bin native_experts.txt exl3.txt tokenizer/vocab.json; do
    if [[ ! -s "${PACK_DIR}/${f}" ]]; then
      pack_ok=0
      break
    fi
  done
  if [[ ! -s "${MODEL_DIR}/maya-exl3.gguf" ]]; then
    pack_ok=0
  fi

  if (( pack_ok == 1 )); then
    log "Reusing existing EXL3 pack at ${PACK_DIR}"
    return 0
  fi

  local disk_now_mib
  disk_now_mib="$(df -Pm /content | awk 'NR==2 {print $4}')"
  if (( disk_now_mib < 4096 )); then
    die "Insufficient /content disk to build EXL3 pack (~3.5 GiB needed, available=${disk_now_mib} MiB)"
  fi

  log "Building Maya EXL3 pack at ${PACK_DIR} via tools/exl3_pack.py"
  python3 "${MAYA_DIR}/tools/exl3_pack.py" --model "${MODEL_DIR}" --out "${PACK_DIR}"

  for f in index.txt dense.bin native_experts.txt exl3.txt tokenizer/vocab.json; do
    [[ -s "${PACK_DIR}/${f}" ]] || die "EXL3 pack missing expected output: ${PACK_DIR}/${f}"
  done
  [[ -s "${MODEL_DIR}/maya-exl3.gguf" ]] || die "EXL3 pack missing ${MODEL_DIR}/maya-exl3.gguf"
}

# ---------------------------------------------------------------------------
# 6. Write /content/maya-glm53-own.json & Launch server.py
# ---------------------------------------------------------------------------
write_config() {
  python3 - "${CONFIG_PATH}" "${MAYA_DIR}" "${PACK_DIR}" "${SELECTED_CTX}" \
    "${VRAM_RESERVE_MIB}" "${KV_FORMAT}" "${USE_RAM_RESIDENT}" "${GPU_IDS_JSON}" \
    "${REMOTE_PORT}" "${ENGINE_LOG_PATH}" "${THINKING_BUDGET}" "${SELECTED_QUANT}" <<'PY'
import json
import pathlib
import sys

(
    cfg_path, maya_dir, pack_dir, ctx, reserve_mib, kv_fmt,
    ram_res, gpu_csv, port, log_path, think_budget, quant_tier
) = sys.argv[1:]

maya_root = pathlib.Path(maya_dir)
args = [
    "--glm-pack", pack_dir,
    "--max-context", str(int(ctx)),
    "--expert-cache", "auto",
    "--vram-reserve-mib", str(int(reserve_mib)),
    "--prefill", "auto",
    "--kv", kv_fmt,
    "--kv-streaming", "on",
]

profile = maya_root / "data" / "expert-profile-glm.bin"
if profile.is_file():
    args += ["--expert-profile", str(profile)]

if int(ram_res) == 1:
    args.append("--glm-ram-resident")

gpus = [int(x) for x in gpu_csv.split(",") if x.strip() != ""]
lib_dirs = [d for d in ("/usr/local/cuda/lib64", "/usr/local/cuda/targets/x86_64-linux/lib") if pathlib.Path(d).is_dir()]

cfg = {
    "exe": str(maya_root / "build" / "maya"),
    "args": args,
    "cwd": maya_dir,
    "tokenizer": str(pathlib.Path(pack_dir) / "tokenizer"),
    "model_name": "glm-5.3-flash",
    "gpu": gpus,
    "sampling": {"temperature": 1.0, "top_p": 0.95},
    "reasoning_effort": "max",
    "thinking_budget": int(think_budget),
    "host": "127.0.0.1",
    "port": int(port),
    "log": log_path,
    "lib_dirs": lib_dirs,
    "env": {
        "MAYA_GLM_KV_INT8": "1",
        "MAYA_GLM_RAM_HEADROOM_GB": "8",
    },
    "installer": {
        "quant": f"GLM-5.3-Flash-Uncensored-{quant_tier}bpw-h6-exl3",
        "draft": "mtp",
    },
}

pathlib.Path(cfg_path).write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
PY
  log "Wrote tuned engine config to ${CONFIG_PATH}"
}

stop_existing_server() {
  if [[ -f "${SERVER_PID_PATH}" ]]; then
    local old_pid
    old_pid="$(tr -d ' \r\n' < "${SERVER_PID_PATH}" || true)"
    if [[ -n "${old_pid}" ]] && kill -0 "${old_pid}" >/dev/null 2>&1; then
      log "Stopping previous server (PID ${old_pid})"
      kill -TERM "${old_pid}" >/dev/null 2>&1 || true
      for _ in $(seq 1 15); do
        kill -0 "${old_pid}" >/dev/null 2>&1 || break
        sleep 1
      done
      kill -KILL "${old_pid}" >/dev/null 2>&1 || true
    fi
    rm -f "${SERVER_PID_PATH}"
  fi
  pkill -f "/content/project-maya/serve/server\.py.*--port ${REMOTE_PORT}([[:space:]]|$)" >/dev/null 2>&1 || true
  # Wait for any exiting maya engine child to release GPU VRAM before restarting
  for _ in $(seq 1 10); do
    pgrep -f "/content/project-maya/build/maya" >/dev/null 2>&1 || break
    sleep 1
  done
  sleep 1
}

dump_failure_logs() {
  printf '\n[provision] ===== DIAGNOSTICS: %s =====\n' "${SERVER_LOG_PATH}" >&2
  if [[ -f "${SERVER_LOG_PATH}" ]]; then
    tail -n 60 "${SERVER_LOG_PATH}" >&2 || true
  else
    printf '(missing %s)\n' "${SERVER_LOG_PATH}" >&2
  fi
  printf '\n[provision] ===== DIAGNOSTICS: %s =====\n' "${ENGINE_LOG_PATH}" >&2
  if [[ -f "${ENGINE_LOG_PATH}" ]]; then
    tail -n 80 "${ENGINE_LOG_PATH}" >&2 || true
  else
    printf '(missing %s)\n' "${ENGINE_LOG_PATH}" >&2
  fi
}

start_and_wait_server() {
  local server_py="${MAYA_DIR}/serve/server.py"
  [[ -f "${server_py}" ]] || die "Maya server entrypoint missing: ${server_py}"

  stop_existing_server
  : > "${SERVER_LOG_PATH}"
  : > "${ENGINE_LOG_PATH}"

  log "Starting Maya OpenAI/Anthropic server on 127.0.0.1:${REMOTE_PORT}"
  # Detach stdio completely so SSH stdin-streamed runs return immediately once ready
  nohup setsid python3 "${server_py}" \
    --engine maya \
    --config "${CONFIG_PATH}" \
    --host 127.0.0.1 \
    --port "${REMOTE_PORT}" \
    </dev/null >"${SERVER_LOG_PATH}" 2>&1 &
  local server_pid=$!
  printf '%s\n' "${server_pid}" > "${SERVER_PID_PATH}"

  local ready_timeout="${READY_TIMEOUT:-1200}"
  if ! [[ "${ready_timeout}" =~ ^[0-9]+$ ]] || (( ready_timeout < 30 )); then
    ready_timeout=1200
  fi
  local deadline=$(( $(date +%s) + ready_timeout ))
  local last_report=0
  local models_json=""

  while (( $(date +%s) < deadline )); do
    if ! kill -0 "${server_pid}" >/dev/null 2>&1; then
      dump_failure_logs
      die "server.py exited prematurely before becoming ready"
    fi

    if models_json="$(curl -sf --max-time 3 "http://127.0.0.1:${REMOTE_PORT}/v1/models" 2>/dev/null)"; then
      log "Server READY (200 OK) at http://127.0.0.1:${REMOTE_PORT}/v1/models"
      printf '%s\n' "${models_json}"
      return 0
    fi

    local now
    now="$(date +%s)"
    if (( now - last_report >= 20 )); then
      last_report="${now}"
      local last_line=""
      if [[ -s "${ENGINE_LOG_PATH}" ]]; then
        last_line="$(tail -n 1 "${ENGINE_LOG_PATH}" | tr -d '\r' || true)"
      elif [[ -s "${SERVER_LOG_PATH}" ]]; then
        last_line="$(tail -n 1 "${SERVER_LOG_PATH}" | tr -d '\r' || true)"
      fi
      log "Waiting for model load on 127.0.0.1:${REMOTE_PORT}... ${last_line}"
    fi
    sleep 2
  done

  dump_failure_logs
  die "Timed out after ${ready_timeout}s waiting for http://127.0.0.1:${REMOTE_PORT}/v1/models"
}

# ---------------------------------------------------------------------------
# 7. Multi-Model Provisioning via Project Maya CLI (MiniMax, Hy4, Ling)
# ---------------------------------------------------------------------------
prepare_maya_sources_only() {
  if [[ ! -f "${MAYA_DIR}/CMakeLists.txt" ]]; then
    log "Cloning ${MAYA_REPO} into ${MAYA_DIR}"
    rm -rf "${MAYA_DIR}"
    git clone --depth 1 "${MAYA_REPO}" "${MAYA_DIR}"
  else
    log "Reusing cached Project Maya repo at ${MAYA_DIR}"
  fi

  local llama_dir="${MAYA_DIR}/third_party/llama.cpp"
  if [[ ! -f "${llama_dir}/ggml/CMakeLists.txt" || ! -d "${llama_dir}/gguf-py" ]]; then
    log "Fetching pinned llama.cpp (${LLAMA_CPP_COMMIT:0:10})"
    local zip_path="/tmp/llama.cpp-${LLAMA_CPP_COMMIT:0:10}.zip"
    local unpack_dir="${MAYA_DIR}/third_party/_unpack"
    rm -rf "${unpack_dir}" "${llama_dir}" "${zip_path}"
    mkdir -p "${unpack_dir}"
    curl -fL --retry 5 --retry-delay 2 -o "${zip_path}" \
      "https://github.com/ggml-org/llama.cpp/archive/${LLAMA_CPP_COMMIT}.zip"
    unzip -q "${zip_path}" -d "${unpack_dir}"
    mv "${unpack_dir}/llama.cpp-${LLAMA_CPP_COMMIT}" "${llama_dir}"
    rm -rf "${unpack_dir}" "${zip_path}"
  else
    log "Reusing cached llama.cpp at ${llama_dir}"
  fi
}

select_maya_native_model() {
  local mem_total_mib=$((VRAM_MIB + RAM_TOTAL_MIB))
  local tier="${QUANT_TIER}"

  case "${MODEL_FAMILY}" in
    minimax)
      if [[ "${tier}" == "auto" ]]; then
        if (( MIN_GPU_VRAM_MIB >= 78000 && mem_total_mib >= 140000 && DISK_AVAIL_MIB >= 135000 )); then
          tier="maya-s"
        else
          tier="maya-xs"
        fi
      fi
      MAYA_SETUP_ID="minimax-${tier}"
      case "${tier}" in
        maya-s)  NEED_DISK_MIB=126000 ;;
        maya-xs) NEED_DISK_MIB=98000 ;;
      esac
      ;;
    hy4)
      if [[ "${tier}" == "auto" ]]; then
        if (( MIN_GPU_VRAM_MIB >= 90000 && DISK_AVAIL_MIB >= 158000 )); then
          tier="maya-l"
        elif (( MIN_GPU_VRAM_MIB >= 78000 && DISK_AVAIL_MIB >= 138000 )); then
          tier="maya-m"
        elif (( MIN_GPU_VRAM_MIB >= 38000 && DISK_AVAIL_MIB >= 122000 )); then
          tier="maya-s"
        else
          tier="maya-xs"
        fi
      fi
      MAYA_SETUP_ID="hy4-flash-${tier}"
      case "${tier}" in
        maya-l)  NEED_DISK_MIB=154000 ;;
        maya-m)  NEED_DISK_MIB=134000 ;;
        maya-s)  NEED_DISK_MIB=120000 ;;
        maya-xs) NEED_DISK_MIB=112000 ;;
      esac
      ;;
    ling)
      if [[ "${tier}" == "auto" ]]; then
        if (( MIN_GPU_VRAM_MIB >= 60000 && DISK_AVAIL_MIB >= 68000 )); then
          tier="maya-l"
        elif (( MIN_GPU_VRAM_MIB >= 46000 && DISK_AVAIL_MIB >= 56000 )); then
          tier="maya-m"
        else
          tier="maya-s"
        fi
      fi
      MAYA_SETUP_ID="ling-3.2-air-${tier}"
      case "${tier}" in
        maya-l) NEED_DISK_MIB=64000 ;;
        maya-m) NEED_DISK_MIB=52000 ;;
        maya-s) NEED_DISK_MIB=42000 ;;
      esac
      ;;
    *)
      die "Unexpected native Maya model family: ${MODEL_FAMILY}"
      ;;
  esac

  SELECTED_QUANT="${tier}"
  CONFIG_PATH="${MAYA_DIR}/maya-${MAYA_SETUP_ID}.json"
  ENGINE_LOG_PATH="/content/maya-${MAYA_SETUP_ID}.log"

  log "Selected Project Maya native model: family=${MODEL_FAMILY} | setup_id=${MAYA_SETUP_ID} | est_disk=${NEED_DISK_MIB} MiB (free=${DISK_AVAIL_MIB} MiB)"
  if [[ ! -f "${CONFIG_PATH}" ]] && (( DISK_AVAIL_MIB < NEED_DISK_MIB )); then
    warn "Available /content disk (${DISK_AVAIL_MIB} MiB) is below estimated requirement (${NEED_DISK_MIB} MiB) for ${MAYA_SETUP_ID}; if another model is cached in ${MODELS_ROOT}, clear it or start a fresh Colab session."
  fi
}

provision_maya_native_model() {
  prepare_maya_sources_only
  select_maya_native_model

  local nvcc_bin
  nvcc_bin="$(command -v nvcc || true)"
  [[ -n "${nvcc_bin}" ]] || die "nvcc not found in PATH=${PATH}"

  local -a maya_args=(
    "${MAYA_DIR}/maya.py"
    --setup
    --model "${MAYA_SETUP_ID}"
    --yes
    --plain
    --no-start
    --backend cuda
    --models-dir "${MODELS_ROOT}"
    --llama-dir "${MAYA_DIR}/third_party/llama.cpp"
    --nvcc "${nvcc_bin}"
    --host 127.0.0.1
    --port "${REMOTE_PORT}"
    --no-speed-calibration
  )
  if [[ "${CTX}" != "auto" ]]; then
    maya_args+=(--context "${CTX}")
  fi
  if [[ "${ABLATION}" != "auto" ]]; then
    maya_args+=(--ablation "${ABLATION}")
  fi

  log "Running Project Maya non-interactive setup for ${MAYA_SETUP_ID}..."
  (
    cd "${MAYA_DIR}"
    MAYA_SH=1 python3 "${maya_args[@]}"
  )

  if [[ ! -f "${CONFIG_PATH}" ]]; then
    local fallback_cfg
    fallback_cfg="$(ls -1t "${MAYA_DIR}"/maya-*.json 2>/dev/null | head -n1 || true)"
    [[ -n "${fallback_cfg}" && -f "${fallback_cfg}" ]] || die "Expected Maya config not found after setup: ${CONFIG_PATH}"
    CONFIG_PATH="${fallback_cfg}"
  fi

  python3 - "${CONFIG_PATH}" "${REMOTE_PORT}" "${ENGINE_LOG_PATH}" <<'PY'
import json, pathlib, sys
cfg_path, port, log_path = pathlib.Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
cfg["host"] = "127.0.0.1"
cfg["port"] = port
cfg["log"] = log_path
cfg_path.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
PY
  log "Verified and normalized Maya config at ${CONFIG_PATH}"
}

main() {
  inspect_hardware
  install_dependencies
  if [[ "${MODEL_FAMILY}" == "glm53-uncensored" ]]; then
    prepare_and_build_maya
    select_tuning
    download_and_pack_model
    write_config
  else
    provision_maya_native_model
  fi
  start_and_wait_server
}

main
