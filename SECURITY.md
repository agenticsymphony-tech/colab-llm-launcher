# Security Policy

## Scope

This policy covers the launcher and provisioning scripts in `m3lonxd/colab-llm-launcher`:

- `launch.sh` — Colab VM allocation, key provisioning, and remote orchestration
- `remote_provision.sh` — Remote Project Maya build, model download/pack, and loopback server launch
- `tunnel.sh` — Local SSH port-forwarding supervisor
- `stop.sh` — Tunnel teardown and Colab session termination
- `test_api.sh` — Local API smoke check client

Upstream components (`google-colab-cli`, `mw00/project-maya`, `ggml-org/llama.cpp`, and model repositories on Hugging Face) have their own security models and release lifecycles.

## Security Model & Best Practices

### 1. SSH `ed25519` Key Hygiene

- `launch.sh` and `tunnel.sh` default to `~/.ssh/id_ed25519_colab` (override with `COLAB_SSH_KEY`).
- When the key does not exist, `ensure_ssh_key` creates the parent directory with mode `0700`, generates an `ed25519` keypair via `ssh-keygen -t ed25519`, and enforces `chmod 600` on the private key. RSA keys are explicitly rejected because Google Colab refuses them.
- Keep `~/.ssh/id_ed25519_colab` dedicated to Colab sessions, never commit private keys or `.ssh/` artifacts to the repository, and remove or rotate keys when retiring an environment.
- Because Google Colab provisions ephemeral VM hosts behind `colab ssh --proxy-mode`, `launch.sh` and `tunnel.sh` pass `-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null`. Do not reuse this pattern or the Colab key against permanent production SSH hosts.

### 2. Localhost-Only Tunnel & Server Binding

- Inside the Colab VM, `remote_provision.sh` configures and launches `server.py` strictly on loopback `127.0.0.1:${REMOTE_PORT}` (default `8090`).
- Locally, `tunnel.sh` opens the forward exclusively on loopback (`-L "127.0.0.1:${LOCAL_PORT}:127.0.0.1:${REMOTE_PORT}"`, default local port `18100`) with `-o ExitOnForwardFailure=yes`.
- Neither script binds `0.0.0.0` or exposes the inference endpoint to LAN/public interfaces. The OpenAI- and Anthropic-compatible endpoints expect placeholder client keys (`sk-local` / `not-needed`) and do not enforce user authentication; if you intentionally front the local port with a reverse proxy, add authentication and TLS there.

### 3. Google Colab Credential & Quota Scope

- Authentication is delegated to your locally authenticated `google-colab-cli` binary (`COLAB_BIN`, default `~/.local/bin/colab`). This repository never stores, reads, or transmits Google OAuth credentials directly.
- `launch.sh` runs allocation with `COLAB_CLI_ASSIGN_RETRIES=0` and immediately aborts in `is_hard_stop_error` on `429`, `401`, `403`, `invalid_grant`, `OAuth`, `credentials`, `token is invalid`, `quota`, or `entitlement` errors so transient failures cannot turn into automated retry storms.
- Always run `./stop.sh --session <session> --port <port>` when finished to terminate local tunnel processes, call `colab stop -s <session>`, and verify `0.00/hr` compute unit usage.

## Reporting a Vulnerability

Please report security issues privately through GitHub Security Advisories:

- <https://github.com/m3lonxd/colab-llm-launcher/security/advisories/new>

Do not open public GitHub issues for sensitive vulnerabilities. Include affected script(s), flags/environment variables, reproduction steps, and observed impact.
