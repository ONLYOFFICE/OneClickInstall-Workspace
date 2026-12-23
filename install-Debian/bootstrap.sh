#!/bin/bash

set -e

# The entry scripts of earlier releases do not load the shared helpers
declare -F die >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

cat<<EOF

#######################################
#  BOOTSTRAP
#######################################

EOF

if ! dpkg -l | grep -q "sudo"; then
	apt_get install -yq sudo
fi

if ! dpkg -l | grep -q "iproute2"; then
	apt_get install -yq iproute2
fi

if ! dpkg -l | grep -q "dirmngr"; then
	apt_get install -yq dirmngr
fi

if ! dpkg -l | grep -q "debian-archive-keyring"; then
	apt_get install -yq debian-archive-keyring || true
fi

if ! dpkg -l | grep -q "debconf-utils"; then
	apt_get install -yq debconf-utils
fi

if ! dpkg -l | grep -q "wget"; then
	apt_get install -yq wget
fi

if ! command -v locale-gen &> /dev/null; then
	apt_get install -yq locales
fi

if ! dpkg -l | grep -q "apt-transport-https"; then
	apt_get install -yq apt-transport-https
fi

if ! dpkg -l | grep -q "software-properties-common"; then
	apt_get install -yq software-properties-common || true
fi

if ! dpkg -s syslog-ng &>/dev/null; then
	apt_get install -yq rsyslog
fi
