#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

for f in ./*.sh tests/*.sh; do
  bash -n "$f"
done

# Unit-check is_hard_stop_error without executing launch.sh main body.
bash -c '
set -e
eval "$(sed -n "/^is_hard_stop_error()/,/^}/p" launch.sh)"
is_hard_stop_error "Error: HTTP 400 quota exceeded" 1
is_hard_stop_error "Error: entitlement check failed" 1
! is_hard_stop_error "Backend rejected accelerator A100 --high-mem" 1
is_hard_stop_error "HTTP 400 invalid request" 1
'

grep -qF 'SERVER_PID_PATH="/content/maya-server-${REMOTE_PORT}.pid"' remote_provision.sh
grep -qE -- '--port \$\{REMOTE_PORT\}\(\[\[:space:\]\]\|\$\)' remote_provision.sh
grep -qF 'BASHPID' tunnel.sh

echo "All offline smoke checks passed."
