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

# A newer RabbitMQ refuses to boot on data whose required feature flags are off (nodes upgraded from older releases keep new flags off), so a broker about to be upgraded turns them all on first
enable_rabbitmq_feature_flags () {
	local update_code
	rpm -q rabbitmq-server >/dev/null 2>&1 || return 0
	{ ${package_manager} -q check-update rabbitmq-server >/dev/null 2>&1; update_code=$?; } || true
	[ "${update_code}" -ne 0 ] || return 0
	# Exit code 100 means an update is pending; any other one is a failed check, and the install that follows may still upgrade the broker
	[ "${update_code}" -eq "${UPDATE_AVAILABLE_CODE}" ] || echo "Warning: could not check for a RabbitMQ update (exit code ${update_code}), enabling its feature flags in case it is upgraded" >&2
	if systemctl is-active --quiet rabbitmq-server; then
		timeout 120 rabbitmqctl enable_feature_flag all >/dev/null || echo "Warning: could not enable all RabbitMQ feature flags; if RabbitMQ fails to start after the update, see /var/log/rabbitmq" >&2
	else
		echo "Warning: RabbitMQ is not running, so its feature flags cannot be enabled before the upgrade; if it fails to start after the update, see /var/log/rabbitmq" >&2
	fi
}

# install-preq.sh moves the localhost rules of PostgreSQL to scram-sha-256, which refuses a role created earlier with an md5 hash, so the Docs password is set again and stored as SCRAM
repair_docs_db_login () {
	local DS_CONFIG="/etc/${package_sysname}/documentserver/local.json" DB_HOST DB_PORT DB_NAME DB_USER DB_PASS HASH_TYPE
	[ -f "${DS_CONFIG}" ] && systemctl is-active --quiet postgresql || return 0
	[ -r /var/lib/pgsql/data/pg_hba.conf ] || { echo "Warning: /var/lib/pgsql/data/pg_hba.conf is missing or unreadable, so the Docs database password is not checked; if Docs cannot log in after a restart, set it again" >&2; return 0; }
	# Only the scram-sha-256 rules refuse an md5 hash, other rules still accept it and leave nothing to repair
	grep -Eq '^host\s+all\s+all\s+(127\.0\.0\.1/32|::1/128)\s+scram-sha-256' /var/lib/pgsql/data/pg_hba.conf 2>/dev/null || return 0
	DB_HOST=$(jq -r '.services.CoAuthoring.sql.dbHost // empty' "${DS_CONFIG}" 2>/dev/null) || true
	DB_PORT=$(jq -r '.services.CoAuthoring.sql.dbPort // empty' "${DS_CONFIG}" 2>/dev/null) || true
	DB_NAME=$(jq -r '.services.CoAuthoring.sql.dbName // empty' "${DS_CONFIG}" 2>/dev/null) || true
	DB_USER=$(jq -r '.services.CoAuthoring.sql.dbUser // empty' "${DS_CONFIG}" 2>/dev/null) || true
	DB_PASS=$(jq -r '.services.CoAuthoring.sql.dbPass // empty' "${DS_CONFIG}" 2>/dev/null) || true
	# Without dbHost and dbPort Docs uses its defaults, localhost:5432
	case "${DB_HOST:-localhost}" in localhost|127.0.0.1|::1) ;; *) return 0 ;; esac
	[[ "${DB_PORT}" =~ ^[0-9]+$ ]] || DB_PORT=5432
	[ -n "${DB_NAME}" ] && [ -n "${DB_USER}" ] && [ -n "${DB_PASS}" ] || return 0
	# The role name goes into SQL unquoted, as the Docs install created it, so only a plain identifier is used
	[[ "${DB_USER}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || { echo "Warning: the Docs database user name ${DB_USER} is not a plain identifier, its password is left as it is" >&2; return 0; }
	# A working login is not enough: a server that has not applied the scram-sha-256 rules yet still accepts the md5 hash, which fails after the next restart
	if PGPASSWORD="${DB_PASS}" psql -h localhost -p "${DB_PORT}" -U "${DB_USER}" -d "${DB_NAME}" -w -c ';' >/dev/null 2>&1; then
		HASH_TYPE=$(printf "SELECT left(rolpassword, 3) FROM pg_authid WHERE rolname = lower('%s');\n" "${DB_USER}" | su - postgres -s /bin/bash -c "psql -p ${DB_PORT} -tAq" 2>/dev/null) || { echo "Warning: could not check how PostgreSQL stores the password of ${DB_USER}; if Docs cannot log in after a restart, set it again" >&2; return 0; }
		[ "${HASH_TYPE}" = "md5" ] || return 0
	fi

	echo "Storing the Docs database password of ${DB_USER} as SCRAM, the hash it had is refused by the scram-sha-256 rules"
	# The session asks for SCRAM itself, as password_encryption in postgresql.conf also waits for a reload; a failure must not stop the update half-way, the check below reports it
	printf "SET password_encryption = 'scram-sha-256';\nALTER USER %s WITH PASSWORD '%s';\n" "${DB_USER}" "${DB_PASS//"'"/"''"}" | su - postgres -s /bin/bash -c "psql -p ${DB_PORT} -q -v ON_ERROR_STOP=1" || true
	PGPASSWORD="${DB_PASS}" psql -h localhost -p "${DB_PORT}" -U "${DB_USER}" -d "${DB_NAME}" -w -c ';' >/dev/null 2>&1 || echo "Warning: Docs still cannot log in to PostgreSQL as ${DB_USER}, check /var/lib/pgsql/data/pg_hba.conf" >&2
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
	# dnf keeps the packages of a failed transaction in its cache, so this does not download them again
	if ! ${package_manager} -y -q "${action}" --downloadonly --downloaddir="${download_dir}" "$@"; then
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
