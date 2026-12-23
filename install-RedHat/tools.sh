#!/bin/bash

set -e

# The entry scripts of earlier releases do not load the shared helpers
declare -F die >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

# Reject unsupported hosts before touching the system
ARCH="$(rpm --eval '%{_arch}')"
if [ "$ARCH" != "x86_64" ]; then
	echo "ONLYOFFICE Workspace doesn't support architecture '$ARCH'"
	exit 1
fi

OS_RELEASE_ID=$(. /etc/os-release; echo "${ID}")
OS_RELEASE_MAJOR=$(. /etc/os-release; echo "${VERSION_ID%%.*}")
# CentOS 8 is end of life and Oracle Linux 8 has no powertools repository, while RHEL, Rocky and AlmaLinux 8 are maintained until 2029
if [[ "${OS_RELEASE_MAJOR}" =~ ^[0-9]+$ ]] && { [[ "${OS_RELEASE_ID}" =~ ^(centos|ol)$ && "${OS_RELEASE_MAJOR}" -lt 9 ]] || [[ "${OS_RELEASE_ID}" =~ ^(rhel|rocky|almalinux)$ && "${OS_RELEASE_MAJOR}" -lt 8 ]]; }; then
	echo "Your ${OS_RELEASE_ID} ${OS_RELEASE_MAJOR} operating system has reached the end of its service life."
	echo "Please consider upgrading your operating system or using a Docker installation."
	exit 1
fi

check_hardware 40960 8000 4

read_continue_installation () {
	# A closed stdin would repeat the question forever
	read -r -p "$RES_CHOICE_INSTALLATION " CHOICE_INSTALLATION || [ -n "$CHOICE_INSTALLATION" ] || { echo; die "no answer on stdin to the question above, run the installer in a terminal or pipe all its answers into it, one per line"; }
	case "$CHOICE_INSTALLATION" in
		y|Y )
			return 0
		;;

		n|N )
			return 1
		;;

		* )
			echo $RES_CHOICE;
			read_continue_installation
		;;
	esac
}
