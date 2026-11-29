#!/usr/bin/env bash
set -euo pipefail

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-18100}"
TIMEOUT="${TIMEOUT:-240}"

usage() {
  cat <<'EOF'
Usage: test_api.sh [--port PORT] [--host HOST] [--timeout SECONDS]
Environment overrides: PORT (default 18100), HOST (default 127.0.0.1), TIMEOUT (default 240)
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --port)
      PORT="${2:?missing value for --port}"
      shift 2
      ;;
    --host)
      HOST="${2:?missing value for --host}"
      shift 2
      ;;
    --timeout)
      TIMEOUT="${2:?missing value for --timeout}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    [0-9]*)
      PORT="$1"
      shift
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then
  echo "ERROR: invalid --port: $PORT" >&2
  exit 2
fi
if ! [[ "$TIMEOUT" =~ ^[0-9]+([.][0-9]+)?$ ]] || ! awk "BEGIN { exit ($TIMEOUT > 0) ? 0 : 1 }"; then
  echo "ERROR: invalid --timeout: $TIMEOUT" >&2
  exit 2
fi

BASE_URL="http://${HOST}:${PORT}"
echo "=== GLM-5.3 API Smoke Test (${BASE_URL}) ==="

python3 - "$BASE_URL" "$TIMEOUT" <<'PY'
import json
import sys
import time
import urllib.error
import urllib.request

base_url = sys.argv[1].rstrip("/")
timeout_s = float(sys.argv[2])


def http_json(method: str, path: str, payload=None, extra_headers=None):
    url = f"{base_url}{path}"
    headers = {"Accept": "application/json"}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    if extra_headers:
        headers.update(extra_headers)
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    t0 = time.monotonic()
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            raw = resp.read().decode("utf-8", errors="replace")
            elapsed = time.monotonic() - t0
            return resp.status, json.loads(raw), elapsed
    except urllib.error.HTTPError as exc:
        elapsed = time.monotonic() - t0
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"{method} {path} returned HTTP {exc.code} in {elapsed:.2f}s: {body}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"{method} {path} connection failed: {exc.reason}") from exc
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{method} {path} returned invalid JSON: {exc}") from exc


# 1. GET /v1/models
print(f"[1/3] GET {base_url}/v1/models")
status, models_body, models_elapsed = http_json("GET", "/v1/models")
if status != 200:
    raise RuntimeError(f"Expected HTTP 200 from /v1/models, got {status}")

models_data = models_body.get("data")
if not isinstance(models_data, list) or not models_data:
    raise RuntimeError(f"/v1/models missing non-empty 'data' list: {models_body}")

first_model = models_data[0]
model_id = first_model.get("id")
if not isinstance(model_id, str) or not model_id.strip():
    raise RuntimeError(f"/v1/models first item missing 'id': {first_model}")

model_status = (first_model.get("status") or {}).get("value")
if model_status == "unloaded":
    raise RuntimeError(f"Served model '{model_id}' reports status=unloaded")

ctx_len = first_model.get("context_length") or (first_model.get("meta") or {}).get("n_ctx")
print(f"  PASS: HTTP {status} ({models_elapsed:.2f}s), model_id={model_id!r}, context_length={ctx_len}")

# 2. POST /v1/chat/completions
print(f"[2/3] POST {base_url}/v1/chat/completions")
openai_payload = {
    "model": model_id,
    "messages": [
        {
            "role": "user",
            "content": "Reply in one concise sentence confirming the OpenAI chat endpoint is working.",
        }
    ],
    "max_tokens": 4096,
    "temperature": 0.2,
}
status, oa_body, oa_elapsed = http_json("POST", "/v1/chat/completions", payload=openai_payload)
if status != 200:
    raise RuntimeError(f"Expected HTTP 200 from /v1/chat/completions, got {status}")

choices = oa_body.get("choices")
if not isinstance(choices, list) or not choices:
    raise RuntimeError(f"/v1/chat/completions missing choices: {oa_body}")

msg = choices[0].get("message") or {}
if msg.get("role") != "assistant":
    raise RuntimeError(f"/v1/chat/completions unexpected role: {msg}")

content = (msg.get("content") or "").strip()
reasoning = (msg.get("reasoning_content") or "").strip()
if not content:
    raise RuntimeError(
        f"/v1/chat/completions returned empty assistant content "
        f"(finish_reason={choices[0].get('finish_reason')!r}, reasoning_len={len(reasoning)}): {oa_body}"
    )

usage = oa_body.get("usage") or {}
completion_tokens = usage.get("completion_tokens")
prompt_tokens = usage.get("prompt_tokens")
if not isinstance(completion_tokens, int) or completion_tokens <= 0:
    raise RuntimeError(f"/v1/chat/completions missing positive integer usage.completion_tokens: {usage}")
if oa_elapsed <= 0:
    raise RuntimeError(f"Invalid elapsed time: {oa_elapsed}")

tok_per_s = completion_tokens / oa_elapsed
preview = " ".join(content.split())
if len(preview) > 160:
    preview = preview[:157] + "..."
print(
    f"  PASS: HTTP {status}, elapsed={oa_elapsed:.2f}s, "
    f"prompt_tokens={prompt_tokens}, completion_tokens={completion_tokens}, "
    f"tok/s={tok_per_s:.2f}"
)
print(f"  Reply: {preview}")

# 3. POST /v1/messages
print(f"[3/3] POST {base_url}/v1/messages")
anthropic_payload = {
    "model": model_id,
    "max_tokens": 512,
    "messages": [
        {
            "role": "user",
            "content": "Reply in one concise sentence confirming the Anthropic Messages API is working.",
        }
    ],
}
anthropic_headers = {
    "anthropic-version": "2023-06-01",
    "x-api-key": "smoke-test",
}
status, ant_body, ant_elapsed = http_json(
    "POST",
    "/v1/messages",
    payload=anthropic_payload,
    extra_headers=anthropic_headers,
)
if status != 200:
    raise RuntimeError(f"Expected HTTP 200 from /v1/messages, got {status}")

if ant_body.get("type") != "message" or ant_body.get("role") != "assistant":
    raise RuntimeError(f"/v1/messages unexpected envelope: {ant_body}")

blocks = ant_body.get("content")
if not isinstance(blocks, list) or not blocks:
    raise RuntimeError(f"/v1/messages missing non-empty content blocks: {ant_body}")

text_parts = [
    b.get("text", "").strip()
    for b in blocks
    if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str)
]
ant_text = " ".join(p for p in text_parts if p)
if not ant_text:
    raise RuntimeError(f"/v1/messages returned no non-empty text block: {blocks}")

ant_usage = ant_body.get("usage") or {}
output_tokens = ant_usage.get("output_tokens")
ant_tps = (
    f", tok/s={(output_tokens / ant_elapsed):.2f}"
    if isinstance(output_tokens, int) and output_tokens > 0 and ant_elapsed > 0
    else ""
)
ant_preview = " ".join(ant_text.split())
if len(ant_preview) > 160:
    ant_preview = ant_preview[:157] + "..."
print(
    f"  PASS: HTTP {status}, elapsed={ant_elapsed:.2f}s, "
    f"output_tokens={output_tokens}{ant_tps}"
)
print(f"  Reply: {ant_preview}")
print("ALL CHECKS PASSED")
PY
