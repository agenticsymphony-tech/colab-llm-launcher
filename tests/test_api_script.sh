#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
A="${ROOT_DIR}/test_api.sh"

"$A" --help | grep -q "Usage:"
rc=0
"$A" --bogus >/dev/null 2>&1 || rc=$?
[[ "$rc" == "2" ]] || { echo "FAIL unknown arg exit $rc" >&2; exit 1; }
for bad in "--port 0" "--port abc" "--timeout 0" "--timeout -1"; do
  rc=0; "$A" $bad >/dev/null 2>&1 || rc=$?
  [[ "$rc" == "2" ]] || { echo "FAIL '$bad' exit $rc" >&2; exit 1; }
done

port_file="$(mktemp)"
server_pid=""
cleanup() {
  rm -f -- "$port_file"
  [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null || true
}
trap cleanup EXIT

python3 - "$port_file" <<'MOCK_PY' &
import http.server, json, sys, time
port_file = sys.argv[1]

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send_json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        time.sleep(0.01)
        if self.path == "/v1/models":
            self._send_json(200, {"data": [{"id": "mock-glm", "context_length": 32768, "status": {"value": "loaded"}}]})
        else:
            self._send_json(404, {"error": "not found"})
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        _ = self.rfile.read(n)
        time.sleep(0.01)
        if self.path == "/v1/chat/completions":
            self._send_json(200, {
                "choices": [{"message": {"role": "assistant", "content": "OpenAI mock ok"}, "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 12, "completion_tokens": 6},
            })
        elif self.path == "/v1/messages":
            self._send_json(200, {
                "type": "message", "role": "assistant",
                "content": [{"type": "text", "text": "Anthropic mock ok"}],
                "usage": {"output_tokens": 5},
            })
        else:
            self._send_json(404, {"error": "not found"})

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(port_file, "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
MOCK_PY
server_pid=$!

for _ in $(seq 1 40); do
  [[ -s "$port_file" ]] && break
  sleep 0.05
done
mock_port="$(cat "$port_file")"
"$A" --host 127.0.0.1 --port "$mock_port" --timeout 10 | grep -q "ALL CHECKS PASSED"
echo "test_api_script.sh ok"
