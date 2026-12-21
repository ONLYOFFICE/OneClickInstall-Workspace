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

# Saves a key file to the given path only when it holds just the pinned primary key and no secret key
save_pinned_key () {
	local KEY_URL="$1" KEY_FINGERPRINT="$2" KEY_PATH="$3" KEY_FILE EXIT_CODE=0
	command -v gpg >/dev/null 2>&1 || ${package_manager} -y install gnupg2
	KEY_FILE="$(mktemp)"
	if ! { [ -n "${KEY_FINGERPRINT}" ] && curl -fsSL --retry 3 --connect-timeout 30 --max-time 120 "${KEY_URL}" -o "${KEY_FILE}" \
		&& [ "$(gpg --show-keys --with-colons "${KEY_FILE}" 2>/dev/null | awk -F: '/^sec:/ {print "secret"; next} /^pub:/ {primary=1; next} primary && /^fpr:/ {print $10; primary=0}' | sort | xargs)" = "${KEY_FINGERPRINT}" ] \
		&& install -m 644 "${KEY_FILE}" "${KEY_PATH}"; }; then
		echo "Error: the signing key ${KEY_URL} could not be downloaded or is not the expected one" >&2
		EXIT_CODE=1
	fi
	rm -f "${KEY_FILE}"
	return "${EXIT_CODE}"
}

# Adds the RabbitMQ repository with pinned keys: packagecloud's setup script trusts every key added to the packagecloud repository, and two unknown keys added on 2026-12-18 broke the install
add_rabbitmq_repo () {
	local REPO_VERSION="$1" KEY_DIR="/etc/pki/rpm-gpg" KEY_PACKAGE
	# The repository file of packagecloud's script lists the unknown keys, so it goes before anything else can fail
	rm -f /etc/yum.repos.d/rabbitmq_rabbitmq-server.repo
	# packagecloud's script imported these two unknown keys into the rpm database from 2026-12-18 on, where they would vouch for packages of any repository; removed before the pinned keys are fetched
	for KEY_PACKAGE in gpg-pubkey-d12966c7 gpg-pubkey-12c9394a; do
		! rpm -q "${KEY_PACKAGE}" >/dev/null 2>&1 || rpm -e --allmatches "${KEY_PACKAGE}" || { echo "Error: the unknown key ${KEY_PACKAGE} could not be removed from the rpm database" >&2; return 1; }
	done
	# The packages of RabbitMQ and Erlang are signed with the RabbitMQ release key
	save_pinned_key "https://github.com/rabbitmq/signing-keys/releases/download/3.0/rabbitmq-release-signing-key.asc" \
		"0A9AF2115F4687BD29803A206B73A36E6026DFCA" "${KEY_DIR}/RPM-GPG-KEY-rabbitmq-release" || return 1
	# With the release key already in the rpm database, yum does not add the packagecloud keys there when it installs a package
	rpm --import "${KEY_DIR}/RPM-GPG-KEY-rabbitmq-release" || return 1
	add_packagecloud_repo rabbitmq-server "${REPO_VERSION}" "8C695B0219AFDEB04A058ED8F4E789204D206F89"
}

# Adds the Erlang repository after add_rabbitmq_repo: packagecloud's setup script leaves its package signatures unchecked, although the packages carry the RabbitMQ release key
add_erlang_repo () {
	add_packagecloud_repo erlang "$1" "2EBDE413D3CE5D35BCD15B7C71C63471DF309A0B"
}

# Adds a RabbitMQ repository of packagecloud whose metadata is checked with its pinned packagecloud key and whose packages with the RabbitMQ release key
add_packagecloud_repo () {
	local REPO_NAME="$1" REPO_VERSION="$2" KEY_FINGERPRINT="$3" KEY_DIR="/etc/pki/rpm-gpg"
	# A repository file of packagecloud's script may list unknown keys, so it goes before anything else can fail
	rm -f "/etc/yum.repos.d/rabbitmq_${REPO_NAME}.repo"
	save_pinned_key "https://packagecloud.io/rabbitmq/${REPO_NAME}/gpgkey" "${KEY_FINGERPRINT}" "${KEY_DIR}/RPM-GPG-KEY-packagecloud-${REPO_NAME}" || return 1
	cat > "/etc/yum.repos.d/rabbitmq_${REPO_NAME}.repo" <<EOF || return 1
[rabbitmq_${REPO_NAME}]
name=rabbitmq_${REPO_NAME}
baseurl=https://packagecloud.io/rabbitmq/${REPO_NAME}/el/${REPO_VERSION}/\$basearch
repo_gpgcheck=1
gpgcheck=1
enabled=1
gpgkey=file://${KEY_DIR}/RPM-GPG-KEY-packagecloud-${REPO_NAME} file://${KEY_DIR}/RPM-GPG-KEY-rabbitmq-release
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
metadata_expire=300
EOF
	# The keyring of the repository may still hold the unknown keys from packagecloud's file, so it is built again from the pinned keys
	rm -rf "/var/cache/dnf/rabbitmq_${REPO_NAME}-"*/pubring
	# Imports the metadata key into the keyring of the repository, as later queries run without -y
	yum -q makecache -y --disablerepo='*' --enablerepo="rabbitmq_${REPO_NAME}"
}
