#!/bin/bash

set -e

# The entry scripts of earlier releases do not load the shared helpers
declare -F die >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

cat<<EOF

#######################################
#  INSTALL APP 
#######################################

EOF
apt_get -y update

if [ "$UPDATE" = "true" ] && [ "$CONTROL_PANEL_INSTALLED" = "true" ]; then
	apt_get install -y --only-upgrade ${package_sysname}-controlpanel
fi

if [ "$UPDATE" = "true" ] && [ "$DOCUMENT_SERVER_INSTALLED" = "true" ]; then	
	ds_pkg_installed_name=$(dpkg -l | grep ${package_sysname}-documentserver | tail -n1 | awk '{print $2}');

	if [ "$INSTALLATION_TYPE" = "GROUPS" ]; then
		apt_get remove -yq ${ds_pkg_installed_name};

		DOCUMENT_SERVER_INSTALLED="false";
		
		DEBIAN_FRONTEND=noninteractive dpkg-reconfigure ${package_sysname}-communityserver		

	fi

	if [ "$INSTALLATION_TYPE" = "WORKSPACE" ]; then
		ds_pkg_name="${package_sysname}-documentserver";
	fi

	if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
		ds_pkg_name="${package_sysname}-documentserver-ee";
	fi

	if [ -n "$ds_pkg_name" ]; then
		if ! dpkg -l ${ds_pkg_name} &> /dev/null; then
			# The documentserver-ee postinst only connects to PostgreSQL, so the role and the database must exist before it
			if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
				# Keep the database settings the installed documentserver already has and fall back to the defaults only without them
				ds_debconf_answer () { echo "GET $DS_COMMON_NAME/$1" | debconf-communicate 2>/dev/null | awk '$1 == 0 { sub(/^0 ?/, ""); print }'; }
				DS_DB_NAME=${DS_DB_NAME:-$(ds_debconf_answer db-name)}
				DS_DB_USER=${DS_DB_USER:-$(ds_debconf_answer db-user)}
				DS_DB_HOST=${DS_DB_HOST:-$(ds_debconf_answer db-host)}
				DS_DB_PWD=${DS_DB_PWD:-$(ds_debconf_answer db-pwd)}
				DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}

				setup_docs_db "${DS_DB_HOST:-localhost}"
			fi
			
			debconf-get-selections | grep ^${ds_pkg_installed_name} | sed s/${ds_pkg_installed_name}/${ds_pkg_name}/g | debconf-set-selections

			if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
				set_debconf "${ds_pkg_name}" "$DS_COMMON_NAME/db-host" select "${DS_DB_HOST:-localhost}"
				set_debconf "${ds_pkg_name}" "$DS_COMMON_NAME/db-pwd" select "$DS_DB_PWD"
				set_debconf "${ds_pkg_name}" "$DS_COMMON_NAME/db-user" select "$DS_DB_USER"
				set_debconf "${ds_pkg_name}" "$DS_COMMON_NAME/db-name" select "$DS_DB_NAME"
			fi
						
			apt_get remove -yq ${ds_pkg_installed_name}
			
			apt_get install -yq ${ds_pkg_name}
			
			DEBIAN_FRONTEND=noninteractive dpkg-reconfigure ${package_sysname}-communityserver	
		else
			apt_get install -y --only-upgrade ${ds_pkg_name};

			# Re-apply the documentserver-ee settings (license path, trial) that communityserver skipped when configured earlier
			if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ] && grep -Eq 'key="license\.file\.path"[[:space:]]+value[[:space:]]*=[[:space:]]*""' /var/www/${package_sysname}/WebStudio/web.appsettings.config; then
				DEBIAN_FRONTEND=noninteractive dpkg-reconfigure ${package_sysname}-communityserver
			fi
		fi				
	fi
fi

# For UPDATE: migrate root from mysql_native_password to caching_sha2_password (removed in MySQL 8.4)
if [ "$UPDATE" = "true" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
	DIR="/var/www/${package_sysname}/WebStudio"
	# The arguments may hold a password, so only the command name is printed
	wait_cmd() { for _ in $(seq 30); do "$@" >/dev/null 2>&1 && return; sleep 1; done; echo "Error: ${1} did not succeed within 30 seconds" >&2; return 1; }
	mysql_is_local() { [[ "$MYSQL_SERVER_HOST" =~ ^(localhost|127\.0\.0\.1)$ ]]; }
	# Stops the temporary server, which accepts any login, and starts the regular one, also after a failed migration
	restore_mysql_service() { kill "$MYSQLD_TMP_PID" 2>/dev/null || true; wait "$MYSQLD_TMP_PID" 2>/dev/null || true; systemctl start mysql || true; }

	MYSQL_SERVER_HOST=$(grep -oP "Server=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	MYSQL_SERVER_DB_NAME=$(grep -oP "Database=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	MYSQL_SERVER_USER=$(grep -oP "User ID=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	# The password may hold "=" and XML entities, whose semicolon does not end it
	MYSQL_SERVER_PASS=$(grep -oP 'Password=\K(&(amp|lt|gt|quot|apos);|[^";])*' "$DIR/web.connections.config" | head -1 | sed "s/&lt;/</g; s/&gt;/>/g; s/&quot;/\"/g; s/&apos;/'/g; s/&amp;/\&/g")

	if mysql_is_local && mysql -h"$MYSQL_SERVER_HOST" -u"$MYSQL_SERVER_USER" -p"$MYSQL_SERVER_PASS" -e ";" 2>&1 | grep -q "mysql_native_password"; then
		# A pending start job can cancel the stop, so repeat it until no mysqld is left
		timeout 60 bash -c "while pgrep -x mysqld >/dev/null; do systemctl stop mysql 2>/dev/null || systemctl kill mysql; sleep 1; done"
		(
			mysqld --user=mysql --skip-grant-tables --skip-networking &
			MYSQLD_TMP_PID=$!
			trap restore_mysql_service EXIT
			{ wait_cmd mysqladmin ping --silent && kill -0 "$MYSQLD_TMP_PID" 2>/dev/null; } || die "temporary mysqld failed to start"
			MYSQL_SQL_PASS=${MYSQL_SERVER_PASS//\\/\\\\}
			MYSQL_SQL_PASS=${MYSQL_SQL_PASS//\'/\'\'}
			MYSQL_ACCOUNTS=""
			while IFS= read -r MYSQL_ACCOUNT; do
				MYSQL_ACCOUNTS+="${MYSQL_ACCOUNTS:+, }${MYSQL_ACCOUNT} IDENTIFIED WITH caching_sha2_password BY '${MYSQL_SQL_PASS}'"
			done < <(mysql -uroot -NBr -e "SELECT CONCAT(QUOTE(User), '@', QUOTE(Host)) FROM mysql.user WHERE User='${MYSQL_SERVER_USER}' AND plugin='mysql_native_password';")
			# One statement changes all the accounts or none, so a failure leaves nobody without a password; stdin keeps it off the command line
			mysql -uroot <<< "FLUSH PRIVILEGES; ALTER USER ${MYSQL_ACCOUNTS};"
		)

		wait_cmd mysql -h"$MYSQL_SERVER_HOST" -u"$MYSQL_SERVER_USER" -p"$MYSQL_SERVER_PASS" -e ";"
	fi

	# Earlier versions of this migration restored the password of only one account of the user, and they changed only a local server
	if mysql_is_local && [ -n "$MYSQL_SERVER_PASS" ]; then
		MYSQL_EMPTY_ACCOUNTS=$(mysql -h"$MYSQL_SERVER_HOST" -u"$MYSQL_SERVER_USER" -p"$MYSQL_SERVER_PASS" -NBe "SELECT CONCAT(User, '@', Host) FROM mysql.user WHERE User='${MYSQL_SERVER_USER}' AND plugin='caching_sha2_password' AND authentication_string='';" 2>/dev/null) || \
			warn "could not check the MySQL accounts of ${MYSQL_SERVER_USER} for empty passwords, as a MySQL administrator run: SELECT User, Host FROM mysql.user WHERE User='${MYSQL_SERVER_USER}' AND plugin='caching_sha2_password' AND authentication_string=''"
		[ -z "$MYSQL_EMPTY_ACCOUNTS" ] || warn "these MySQL accounts have no password, set one with ALTER USER: ${MYSQL_EMPTY_ACCOUNTS//$'\n'/ }"
	fi
fi

if [ "$UPDATE" = "true" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
	CURRENT_VERSION=$(dpkg-query -W -f='${Version}' "${package_sysname}-communityserver")
	AVAILABLE_VERSION=$(apt-cache show "${package_sysname}-communityserver" | awk '/Version:/{print $2}' | sort -V | tail -n 1)

	apt_get install -o DPkg::options::="--force-confnew" -y --only-upgrade ${package_sysname}-communityserver elasticsearch=7.16.3
	
	if [[ "$CURRENT_VERSION" = "$AVAILABLE_VERSION" ]] && [[ "$CURRENT_MYSQL_VERSION" != "$AVAILABLE_MYSQL_VERSION" ]]; then
		DEBIAN_FRONTEND=noninteractive dpkg-reconfigure ${package_sysname}-communityserver
	fi
fi

if [ "$UPDATE" = "true" ] && [ "$XMPP_SERVER_INSTALLED" = "true" ]; then
	apt_get install -y --only-upgrade ${package_sysname}-xmppserver
fi

if [ "$INSTALLATION_TYPE" != "GROUPS" ] && [ "$DOCUMENT_SERVER_INSTALLED" = "false" ]; then
	DS_PORT=${DS_PORT:-8083}
	DS_COMMON_NAME=${DS_COMMON_NAME:-ds}

	DS_JWT_ENABLED=${DS_JWT_ENABLED:-true}
	DS_JWT_SECRET="$(random_string 32)"
	DS_JWT_HEADER="AuthorizationJwt"

	set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/ds-port" select "$DS_PORT"
	set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/jwt-enabled" select "${DS_JWT_ENABLED}"
	set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/jwt-secret" select "${DS_JWT_SECRET}"
	set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/jwt-header" select "${DS_JWT_HEADER}"

	ds_pkg_name="${package_sysname}-documentserver"
	if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
		# setup_docs_db would use a saved or a random password, Workspace keeps the default one
		DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}

		# The package answers below leave the database host at localhost
		setup_docs_db localhost

		set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/db-pwd" select "$DS_DB_PWD"
		set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/db-user" select "$DS_DB_USER"
		set_debconf "${package_sysname}-documentserver" "$DS_COMMON_NAME/db-name" select "$DS_DB_NAME"
		
		ds_pkg_name+="-ee"
	fi
	
	apt_get install -yq "$ds_pkg_name"
fi

if [ "$CONTROL_PANEL_INSTALLED" = "false" ]; then
	CP_PORT=${CP_PORT:-8082};

	# setup default port
	set_debconf "${package_sysname}-controlpanel" "${package_sysname}-controlpanel/port" select "$CP_PORT"

	apt_get install -yq ${package_sysname}-controlpanel
fi

if [ "$COMMUNITY_SERVER_INSTALLED" = "false" ]; then
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/ds-jwt-enabled" select "${DS_JWT_ENABLED}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/ds-jwt-secret" select "${DS_JWT_SECRET}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/ds-jwt-secret-header" select "${DS_JWT_HEADER}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/db-host" select "${MYSQL_SERVER_HOST}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/db-user" select "${MYSQL_SERVER_USER}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/db-pwd" select "${MYSQL_SERVER_PASS}"
	set_debconf "${package_sysname}" "${package_sysname}-communityserver/db-name" select "${MYSQL_SERVER_DB_NAME}"

	apt_get install -yq ${package_sysname}-communityserver
fi

if [ "$INSTALLATION_TYPE" != "GROUPS" ] && [ "$XMPP_SERVER_INSTALLED" = "false" ]; then
	set_debconf "${package_sysname}" "${package_sysname}-xmppserver/db-host" select "${MYSQL_SERVER_HOST}"
	set_debconf "${package_sysname}" "${package_sysname}-xmppserver/db-user" select "${MYSQL_SERVER_USER}"
	set_debconf "${package_sysname}" "${package_sysname}-xmppserver/db-pwd" select "${MYSQL_SERVER_PASS}"
	set_debconf "${package_sysname}" "${package_sysname}-xmppserver/db-name" select "${MYSQL_SERVER_DB_NAME}"

	apt_get install -yq ${package_sysname}-xmppserver
	
	DEBIAN_FRONTEND=noninteractive dpkg-reconfigure ${package_sysname}-communityserver

fi

NGINX_ROOT_DIR="/etc/nginx"

cp -f ${NGINX_ROOT_DIR}/includes/${package_sysname}-communityserver-nginx.conf.template ${NGINX_ROOT_DIR}/nginx.conf

NGINX_WORKER_PROCESSES=${NGINX_WORKER_PROCESSES:-$(grep processor /proc/cpuinfo | wc -l)};
NGINX_WORKER_CONNECTIONS=${NGINX_WORKER_CONNECTIONS:-$(ulimit -n)};

sed 's/^worker_processes.*/'"worker_processes ${NGINX_WORKER_PROCESSES};"'/' -i ${NGINX_ROOT_DIR}/nginx.conf
sed 's/worker_connections.*/'"worker_connections ${NGINX_WORKER_CONNECTIONS};"'/' -i ${NGINX_ROOT_DIR}/nginx.conf

if ! id "nginx" &>/dev/null; then
	systemctl stop nginx

	rm -dfr /var/log/nginx/*
	rm -dfr /var/cache/nginx/*
	useradd -s /bin/false nginx

	systemctl start nginx
else
	systemctl restart nginx
fi

# Docs 10.0.5+ admits only ds and the nginx workers' group to its data dir, and its postinst saw the nginx user from before the nginx.conf swap
DS_DATA_DIR="/var/lib/${package_sysname}/documentserver"
read -r NGINX_USER NGINX_GROUP _ < <(sed -n 's/^[[:space:]]*user[[:space:]]\+\([^;]*\);.*/\1/p' "${NGINX_ROOT_DIR}/nginx.conf" | head -n 1) || true
NGINX_GROUP=${NGINX_GROUP:-$NGINX_USER}
if [ -n "$NGINX_GROUP" ] && [ -d "$DS_DATA_DIR" ] && [[ "$(stat -L -c %A "$DS_DATA_DIR")" != *x ]] && [ "$(stat -L -c %G "$DS_DATA_DIR")" != "$NGINX_GROUP" ]; then
	chgrp "$NGINX_GROUP" "$DS_DATA_DIR" || warn "could not give the nginx group ${NGINX_GROUP} access to ${DS_DATA_DIR}, Docs may answer 403"
fi

[ "${MAKESWAP}" != "true" ] || make_swap_on_low_memory /app_swapfile

echo ""
echo "$RES_INSTALL_SUCCESS"
echo "$RES_PROPOSAL"
echo "$RES_QUESTIONS"
echo ""
