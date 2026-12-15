#!/bin/bash

set -e

command_exists () {
	type "$1" &> /dev/null;
}

if [ "$SKIP_HARDWARE_CHECK" != "true" ]; then
	check_hardware
fi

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
        DISTRIB_CODENAME=$(grep "VERSION=" /etc/os-release |awk -F= {' print $2'}|sed s/\"//g |sed s/[0-9]//g | sed s/\)$//g |sed s/\(//g | tr -d '[:space:]')
        DISTRIB_RELEASE=$(grep "VERSION_ID=" /etc/os-release |awk -F= {' print $2'}|sed s/\"//g |sed s/[0-9]//g | sed s/\)$//g |sed s/\(//g | tr -d '[:space:]')
fi

DIST=`echo "$DIST" | tr '[:upper:]' '[:lower:]' | xargs`;
DISTRIB_CODENAME=`echo "$DISTRIB_CODENAME" | tr '[:upper:]' '[:lower:]' | xargs`;
REV=`echo "$REV" | xargs`;
[ "$DIST" = "debian" ] && REV="${REV%%.*}"

[ "$DISTRIB_CODENAME" = "kinetic" ] || [ "$DISTRIB_CODENAME" = "lunar" ] && { DISTRIB_CODENAME="jammy"; REV="22.04"; } || true

WEB_ROOT="/var/www/${package_sysname}"

docs_installed() {
	dpkg-query -W -f='${Status}\n' "${package_sysname}-documentserver" "${package_sysname}-documentserver-de" "${package_sysname}-documentserver-ee" 2>/dev/null | grep -q "^install ok installed"
}

# Docs 10.0.5+ runs its scripts only under a root-owned web root, Community Server up to 12.9.1 chowns it to onlyoffice; force: Docs is about to be installed
give_web_root_to_root() {
	[ "$1" = "force" ] || docs_installed || return 0
	if [ -d "${WEB_ROOT}" ] && [ "$(stat -L -c %U:%G "${WEB_ROOT}")" != "root:root" ]; then
		chown root:root "${WEB_ROOT}" && chmod 755 "${WEB_ROOT}"
	fi
}
