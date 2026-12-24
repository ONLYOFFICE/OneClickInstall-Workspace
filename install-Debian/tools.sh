#!/bin/bash

set -e

# The entry scripts of earlier releases do not load all the shared helpers
declare -F limit_nginx_workers >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

# Reject unsupported hosts before touching the system
ARCH="$(dpkg --print-architecture)"
[ "$ARCH" = "amd64" ] || die "ONLYOFFICE Workspace doesn't support architecture '$ARCH'"

detect_debian_release
check_debian_release 22 12

check_hardware 40960 8000 4
