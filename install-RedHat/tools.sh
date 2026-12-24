#!/bin/bash

set -e

# The entry scripts of earlier releases do not load all the shared helpers
declare -F limit_nginx_workers >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

# Reject unsupported hosts before touching the system
ARCH="$(rpm --eval '%{_arch}')"
[ "$ARCH" = "x86_64" ] || die "ONLYOFFICE Workspace doesn't support architecture '$ARCH'"

OS_RELEASE_ID=$(. /etc/os-release; echo "${ID}")
OS_RELEASE_MAJOR=$(. /etc/os-release; echo "${VERSION_ID%%.*}")
# RHEL, Rocky and AlmaLinux 8 are maintained until 2029, but CentOS 8 is end of life and Oracle Linux 8 has no powertools repository
if [[ "$OS_RELEASE_MAJOR" =~ ^[0-9]+$ ]] && [[ "$OS_RELEASE_MAJOR" -lt 8 || ( "$OS_RELEASE_ID" =~ ^(centos|ol)$ && "$OS_RELEASE_MAJOR" -lt 9 ) ]]; then
    die_end_of_life "$OS_RELEASE_ID $OS_RELEASE_MAJOR"
fi

check_hardware 40960 8000 4
