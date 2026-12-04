#!/bin/bash

set -e

if [ "$SKIP_HARDWARE_CHECK" != "true" ]; then
	check_hardware
fi

read_continue_installation () {
	# A closed stdin would repeat the question forever
	read -r -p "$RES_CHOICE_INSTALLATION " CHOICE_INSTALLATION || [ -n "$CHOICE_INSTALLATION" ] || { echo; echo "Error: no answer on stdin to the question above, run the installer in a terminal or pipe all its answers into it, one per line" >&2; exit 1; }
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

# A dependency can upgrade openssl-libs past the version the installed OpenSSH was built for; sshd then drops every new connection
openssh_openssl_mismatch () {
	rpm -q openssh >/dev/null 2>&1 && { /usr/sbin/sshd -t 2>&1; ssh -V 2>&1; } | grep -q "OpenSSL version mismatch"
}

# Upgrades OpenSSH to match; a failure only warns, since the installation itself has succeeded
repair_openssh_after_openssl_upgrade () {
	openssh_openssl_mismatch || return 0
	echo "OpenSSH does not match the upgraded OpenSSL, upgrading OpenSSH"
	${package_manager} -y upgrade "openssh*" || true
	if openssh_openssl_mismatch; then
		echo "WARNING: OpenSSH still does not match OpenSSL, new SSH connections will fail until OpenSSH is upgraded"
	fi
}
