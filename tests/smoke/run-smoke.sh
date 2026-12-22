#!/bin/bash
# Run smoke.py against an installed Workspace; its env is described at the top of smoke.py

set -euo pipefail
cd "$(dirname "$0")"

selenium_started=""
cleanup() {
  local status=$?
  [[ -z $selenium_started ]] || docker rm -f workspace-smoke-selenium >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

PIP_BREAK_SYSTEM_PACKAGES=1 pip install -q --disable-pip-version-check "selenium==4.27.1"

# Without a local Chrome the browser runs in a container; the WebDriver port stays on loopback, VNC is off
if [[ -z ${SELENIUM_REMOTE_URL:-} ]] && ! command -v google-chrome >/dev/null; then
  docker run -d --name workspace-smoke-selenium --network host --shm-size 2g \
    -e SE_OPTS="--host 127.0.0.1" -e SE_START_VNC=false selenium/standalone-chromium:latest >/dev/null
  selenium_started=1
  timeout 120 bash -c 'until curl -sf http://127.0.0.1:4444/status | grep -qE "\"ready\":\s*true"; do sleep 2; done' \
    || { echo "::error::selenium container is not ready"; exit 1; }
  export SELENIUM_REMOTE_URL=http://127.0.0.1:4444
fi

python3 smoke.py
