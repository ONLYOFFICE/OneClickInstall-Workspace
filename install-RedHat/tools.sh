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

WEB_ROOT="/var/www/${package_sysname}"

docs_installed() {
	rpm -qa --qf '%{NAME}\n' | grep -qE "^${package_sysname}-documentserver(-de|-ee)?$"
}

# Docs 10.0.5+ runs its scripts only under a root-owned web root
give_web_root_to_root() {
	docs_installed || return 0
	if [ -d "${WEB_ROOT}" ] && [ "$(stat -L -c %U:%G "${WEB_ROOT}")" != "root:root" ]; then
		chown root:root "${WEB_ROOT}" && chmod 755 "${WEB_ROOT}"
	fi
}

# Docs 10.0.5+ declares the web root root:root, Community/XMPP Server up to 12.9.1 onlyoffice: when dnf fails on just that conflict, install with rpm --replacefiles
install_over_web_root_conflict() {
	local action=$1 output_file download_dir rpm_file package_nevra rc
	local own_files=() dependency_packages=()
	shift
	give_web_root_to_root
	output_file=$(mktemp)
	LC_ALL=C ${package_manager} -y "${action}" "$@" 2>&1 | tee "${output_file}"
	rc=${PIPESTATUS[0]}
	if [ "${rc}" -eq 0 ] || ! grep -qF "  file ${WEB_ROOT} from install of " "${output_file}" || \
		grep -F "conflicts with file from package" "${output_file}" | grep -qvF "  file ${WEB_ROOT} from install of "; then
		rm -f "${output_file}"
		give_web_root_to_root
		return "${rc}"
	fi
	rm -f "${output_file}"
	echo "Note: ${WEB_ROOT} is declared with different owners by the installed and the new packages; installing $* with --replacefiles."
	download_dir=$(mktemp -d -p /var/tmp)
	# dnf keeps the packages of a failed transaction in its cache, so this does not download them again; keepcache stops it from deleting the copies at the dependency install below
	if ! ${package_manager} -y -q "${action}" --downloadonly --downloaddir="${download_dir}" --setopt=keepcache=1 "$@"; then
		echo "ERROR: cannot download $*." >&2
		rm -rf "${download_dir}"
		return 1
	fi
	for rpm_file in "${download_dir}"/*.rpm; do
		[ -e "${rpm_file}" ] || continue
		package_nevra=$(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}' "${rpm_file}")
		# Third-party dependencies go through the package manager, so its repository signature checks apply
		if [[ "${package_nevra}" != "${package_sysname}-"* ]]; then
			dependency_packages+=("${package_nevra}")
		elif ! rpm -K "${rpm_file}" | grep -q "signatures OK"; then
			echo "ERROR: ${rpm_file##*/} has no valid signature." >&2
			rm -rf "${download_dir}"
			return 1
		else
			own_files+=("${rpm_file}")
		fi
	done
	if [ ${#dependency_packages[@]} -gt 0 ] && ! ${package_manager} -y install "${dependency_packages[@]}"; then
		echo "ERROR: cannot install the dependencies of $*." >&2
		rm -rf "${download_dir}"
		return 1
	fi
	if ! rpm -Uvh --replacefiles "${own_files[@]}"; then
		echo "ERROR: cannot install $* over ${WEB_ROOT}." >&2
		rm -rf "${download_dir}"
		return 1
	fi
	rm -rf "${download_dir}"
	give_web_root_to_root
}
