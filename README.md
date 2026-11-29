# Colab LLM Launcher — Multi-Model & Multi-GPU Google Colab LLM Runner

<p align="center">
  <img src="https://img.shields.io/badge/platform-Linux%20%7C%20Google%20Colab-4285F4?style=flat-square" alt="Platform: Linux | Google Colab">
  <img src="https://img.shields.io/badge/engine-Project%20Maya-ff6b4a?style=flat-square" alt="Engine: Project Maya">
  <img src="https://img.shields.io/badge/API-OpenAI%20%7C%20Anthropic-50fa7b?style=flat-square" alt="API: OpenAI | Anthropic Compatible">
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-8f8a7f?style=flat-square" alt="License: MIT"></a>
</p>

<p align="center"><b>English</b> · <a href="./README.tr.md">Türkçe</a></p>

`colab-llm-launcher` runs large open-weight Mixture-of-Experts LLMs (**GLM-5.3-Flash Uncensored 321B**, **MiniMax-M3.1-Flash 428B**, **Hy4-Flash 220B**, and **Ling-3.2-air 128B**) on Google Colab GPUs (`A100`, `G4`, `L4`) using **Project Maya (`mw00/project-maya`)** and exposes them locally over a secure SSH tunnel as OpenAI- and Anthropic-compatible APIs.

## Supported Models (`--model`)

| Model (`--model`) | Parameters | Supported Quants (`--quant`) | Approx. Size | Engine | Highlights |
| --- | --- | --- | --- | --- | --- |
| **`glm53-uncensored`** *(default)* | 321B (18B active) | `auto`, `2.51`, `3.05`, `4.05` *(MikeRoz EXL3)* | ~98 / 118 / 154 GiB | `maya` | Uncensored (abliterated), live-verified on A100 80GB High-RAM |
| **`minimax`** (`MiniMax-M3.1-Flash`) | 428B | `auto`, `maya-xs`, `maya-s` *(Maya GGUF)* | ~87 / 114 GiB | `maya-mm3` | 1M trained context window, runtime refusal-ablation via `--ablation on` |
| **`hy4`** (`Hy4-Flash`) | 220B | `auto`, `maya-xs`, `maya-s`, `maya-m`, `maya-l` | ~101 – 142 GiB | `maya-hy4` | Multimodal (`mmproj` vision) + DFly2/MTP speculative drafter |
| **`ling`** (`Ling-3.2-air`) | 128B | `auto`, `maya-s`, `maya-m`, `maya-l` | ~34 / 43 / 55 GiB | `maya-ling` | Fits completely inside 80 GB A100 VRAM, multimodal (`mmproj`) |

List all supported models and presets directly in the terminal:

```bash
./launch.sh --list-models
```

## How It Works (Multi-GPU Allocation & Safety)

1. **Session Reuse:** `launch.sh` first queries `colab status -s <session>` and reattaches directly if the VM is already running.
2. **Quota-Safe Multi-GPU Allocation (`--gpu auto`):** Probes GPUs in deterministic order without retry loops (`COLAB_CLI_ASSIGN_RETRIES=0`) and aborts immediately on `429` / `401` / `403` / quota / entitlement errors:
   - `A100 --high-mem` (single fallback to standard `A100` if the high-mem shape is rejected)
   - `G4` (without `--high-mem`)
   - `L4` (without `--high-mem`)
3. **Hardware-Aware Remote Provisioning (`remote_provision.sh`):**
   - Reads the VM's CUDA `compute_cap` (`sm_80`, `sm_89`, `sm_120`) and builds `mw00/project-maya` targeting that exact architecture.
   - Dynamically sizes EXL3 quant (`2.51` / `3.05` / `4.05`), context length, and VRAM/RAM placement for `glm53-uncensored` based on live VRAM, host RAM, CPU, and `/content` disk headroom.
   - Executes SHA-256 verified setup via `maya.py --setup --yes --no-start` for `minimax`, `hy4`, and `ling`.
   - Binds the inference server strictly to loopback `127.0.0.1:8090` inside the VM and waits until `/v1/models` responds `200 OK` (`READY_TIMEOUT`, default `1200s`).
4. **Detached Local SSH Tunnel (`tunnel.sh`):** Establishes `127.0.0.1:18100 -> 127.0.0.1:8090` over `colab ssh --proxy-mode`, detaches cleanly via `setsid`, and prints ready-to-paste client configs using the detected model ID.

## Prerequisites

- Authenticated [`google-colab-cli`](https://github.com/google/colab-cli) binary (defaults to `~/.local/bin/colab`, overridable via `COLAB_BIN`)
- `ed25519` SSH key (defaults to `~/.ssh/id_ed25519_colab`; generated automatically if missing — Colab does not accept RSA keys)

## Quick Start

```bash
git clone https://github.com/m3lonxd/colab-llm-launcher.git
cd colab-llm-launcher
```

### Launch Examples

```bash
# 1. GLM-5.3-Flash Uncensored (321B, default)
./launch.sh --bg

# 2. MiniMax-M3.1-Flash (428B) — auto or Maya-S quant with ablation
./launch.sh --model minimax --bg
./launch.sh --model minimax --quant maya-s --ablation on --bg

# 3. Hy4-Flash (220B, multimodal)
./launch.sh --model hy4 --quant maya-m --bg

# 4. Ling-3.2-air (128B — fits cleanly inside 80GB VRAM)
./launch.sh --model ling --quant maya-l --bg

# Specific GPU, quant, and context length
./launch.sh --model glm53-uncensored --gpu A100 --high-mem --quant 3.05 --ctx 131072 --bg
```

> **Disk note:** Colab's `/content` volume is ~236 GB. When switching between very large checkpoints (e.g. `glm53-uncensored` to `minimax` or `hy4`), start a fresh Colab session or clean `/content/models/*` first.

## CLI Options

### `./launch.sh`

| Option | Default | Description |
| --- | --- | --- |
| `--model`, `-m` | `glm53-uncensored` | `glm53-uncensored`, `minimax`, `hy4`, `ling` |
| `--list-models` | — | Print supported models and example commands |
| `--gpu` | `auto` | `auto`, `A100`, `G4`, `L4` |
| `--quant` | `auto` | Model-specific quant (see `--list-models`) |
| `--ctx` | `auto` | `auto`, `32768`, `65536`, `131072`, `262144` |
| `--ablation` | `auto` | `auto`, `on`, `off` (Maya runtime refusal ablation) |
| `--port`, `-p` | `18100` | Local loopback port (`127.0.0.1`) |
| `--remote-port` | `8090` | Remote server port on the Colab VM |
| `--session`, `-s` | `glm53-own` | Colab session name |
| `--high-mem` | off | Request High-RAM VM shape (ignored for `G4`/`L4`) |
| `--bg` | off | Leave SSH tunnel running in background once `/v1/models` is ready |

### `./tunnel.sh`

Reconnect only the local SSH tunnel to an active session:

```bash
./tunnel.sh --session glm53-own --port 18100 --bg
```

Runtime PID and log files are written to `/tmp/glm53-colab-<session>-<port>.pid` and `/tmp/glm53-colab-<session>-<port>.log`.

## Connecting Clients (Web UI, OpenAI & Claude Code)

### Web UI
Open in your browser:
```text
http://127.0.0.1:18100/
```

### OpenAI-Compatible Clients
```bash
export OPENAI_BASE_URL="http://127.0.0.1:18100/v1"
export OPENAI_API_KEY="sk-local"
```

### Anthropic API & Claude Code
```bash
export ANTHROPIC_BASE_URL="http://127.0.0.1:18100"
export ANTHROPIC_AUTH_TOKEN="sk-local"
export ANTHROPIC_API_KEY="sk-local"
claude --model "<model-id-from-v1-models>"
```

### Live API Smoke Test
```bash
./test_api.sh
```

## Stopping & Cost Safety (`./stop.sh`)

Always tear down your session when done to stop Colab compute unit consumption:

```bash
./stop.sh --session glm53-own --port 18100
```

`stop.sh` terminates the local tunnel PID & SSH port forwards, runs `colab stop -s <session>`, and prints `colab sessions` and `colab usage` confirming `0.00/hr`.

---

## More by m3lon

[Computer Use Linux](https://github.com/m3lonxd/computer-use-linux) ([site](https://computeruselinux.vercel.app)) · [Zen Browser Lite](https://github.com/m3lonxd/zen-browser-lite) ([site](https://zenbrowserlite.vercel.app)) · [NexGuard](https://github.com/m3lonxd/nexguard) ([site](https://nexguard.duckdns.org)) · [MAD68 HE Studio](https://github.com/m3lonxd/mad68-linux) · [YouTube](https://www.youtube.com/@m3lonxd)

---

Maintained by [m3lon (m3lonxd)](https://github.com/m3lonxd).
