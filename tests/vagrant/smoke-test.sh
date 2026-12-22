#!/bin/bash
# Run the Workspace smoke test from the runner against the VM through the ports the Vagrantfile forwards

set -e
cd "$(dirname "$0")"

if ! vagrant status | grep -q "running"; then
  echo "VM is not running, skipping smoke test"
  exit 0
fi

# Docs hands the portal links with the Host the browser used (localhost:8080), so the portal must answer on 8080 inside the VM too
bash vm-exec.sh 'conf=$(grep -l "includes/onlyoffice-communityserver-" /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf 2>/dev/null | head -n1)
  [ -n "$conf" ] || { echo "no nginx config of the portal found"; exit 1; }
  grep -q "listen 8080;" "$conf" || sed -i "0,/listen 80;/s//listen 80;\n\tlisten 8080;/" "$conf"
  nginx -t && systemctl reload nginx' \
  || { echo "::error::failed to expose port 8080 inside the VM"; exit 1; }

WS_URL=http://localhost:8080 WS_SERVICES=systemd WS_EXEC="bash $PWD/vm-exec.sh" \
  bash ../smoke/run-smoke.sh
