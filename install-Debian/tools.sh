#!/bin/bash

set -e

# Reject unsupported hosts before touching the system
ARCH="$(dpkg --print-architecture)"
if [ "$ARCH" != "amd64" ]; then
	echo "ONLYOFFICE Workspace doesn't support architecture '$ARCH'"
	exit 1
fi

OS_RELEASE_ID=$(. /etc/os-release; echo "${ID}")
OS_RELEASE_MAJOR=$(. /etc/os-release; echo "${VERSION_ID%%.*}")
# Testing/unstable Debian has no numeric release and is not checked
if [[ "${OS_RELEASE_MAJOR}" =~ ^[0-9]+$ ]] && [[ ( "${OS_RELEASE_ID}" == "ubuntu" && "${OS_RELEASE_MAJOR}" -lt 22 ) || ( "${OS_RELEASE_ID}" == "debian" && "${OS_RELEASE_MAJOR}" -lt 12 ) ]]; then
	echo "Your ${OS_RELEASE_ID} ${OS_RELEASE_MAJOR} operating system has reached the end of its service life."
	echo "Please consider upgrading your operating system or using a Docker installation."
	exit 1
fi

check_hardware 40960 8000 4

command_exists () {
	type "$1" &> /dev/null;
}

hold_package_version() {
	packages=("mono-complete" "mono-webserver-hyperfastcgi" "dotnet-*" "aspnetcore-*" elasticsearch redis-server rabbitmq-server )

	UNATTENDED_UPGRADES_FILE="/etc/apt/apt.conf.d/50unattended-upgrades"
	if [ -f ${UNATTENDED_UPGRADES_FILE} ] && grep -q "Package-Blacklist" ${UNATTENDED_UPGRADES_FILE}; then
		for package in "${packages[@]}"; do 
			if ! grep -q "$package" ${UNATTENDED_UPGRADES_FILE}; then
				sed -i "/Package-Blacklist/a \\\t\"$package\";" ${UNATTENDED_UPGRADES_FILE}
			fi
		done
		
		if systemctl list-units --type=service --state=running | grep -q "unattended-upgrades"; then
			systemctl restart unattended-upgrades
		fi
	fi
}

REV=`cat /etc/debian_version`
DIST='Debian'
if [ -f /etc/lsb-release ] ; then
        DIST=`cat /etc/lsb-release | grep '^DISTRIB_ID' | awk -F=  '{ print $2 }'`
        REV=`cat /etc/lsb-release | grep '^DISTRIB_RELEASE' | awk -F=  '{ print $2 }'`
        DISTRIB_CODENAME=`cat /etc/lsb-release | grep '^DISTRIB_CODENAME' | awk -F=  '{ print $2 }'`
        DISTRIB_RELEASE=`cat /etc/lsb-release | grep '^DISTRIB_RELEASE' | awk -F=  '{ print $2 }'`
elif [ -f /etc/lsb_release ] || [ -f /usr/bin/lsb_release ] ; then
        DIST=`lsb_release -a 2>&1 | grep 'Distributor ID:' | awk -F ":" '{print $2 }'`
        REV=`lsb_release -a 2>&1 | grep 'Release:' | awk -F ":" '{print $2 }'`
        DISTRIB_CODENAME=`lsb_release -a 2>&1 | grep 'Codename:' | awk -F ":" '{print $2 }'`
        DISTRIB_RELEASE=`lsb_release -a 2>&1 | grep 'Release:' | awk -F ":" '{print $2 }'`
elif [ -f /etc/os-release ] ; then
        DISTRIB_CODENAME=$(grep "VERSION=" /etc/os-release |awk -F= '{print $2}'|sed s/\"//g |sed s/[0-9]//g | sed s/\)$//g |sed s/\(//g | tr -d '[:space:]')
        DISTRIB_RELEASE=$(grep "VERSION_ID=" /etc/os-release |awk -F= '{print $2}'|sed s/\"//g |sed s/[0-9]//g | sed s/\)$//g |sed s/\(//g | tr -d '[:space:]')
fi

DIST=`echo "$DIST" | tr '[:upper:]' '[:lower:]' | xargs`;
DISTRIB_CODENAME=`echo "$DISTRIB_CODENAME" | tr '[:upper:]' '[:lower:]' | xargs`;
REV=`echo "$REV" | xargs`;
[ "$DIST" = "debian" ] && REV="${REV%%.*}"

[ "$DISTRIB_CODENAME" = "kinetic" ] || [ "$DISTRIB_CODENAME" = "lunar" ] && { DISTRIB_CODENAME="jammy"; REV="22.04"; } || true
