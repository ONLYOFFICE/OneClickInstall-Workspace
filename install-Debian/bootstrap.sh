#!/bin/bash

set -e

# The entry scripts of earlier releases do not load all the shared helpers
declare -F limit_nginx_workers >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

print_title "BOOTSTRAP"

# sudo-ldap and sudo-rs have the command too, and the sudo package would replace sudo-ldap
command -v sudo >/dev/null 2>&1 || install_missing_packages sudo
install_missing_packages iproute2 dirmngr debconf-utils wget apt-transport-https locales
# syslog-ng does the work of rsyslog
package_installed syslog-ng || install_missing_packages rsyslog

# Not every release has these packages
install_missing_packages debian-archive-keyring || true
install_missing_packages software-properties-common || true
