#!/bin/bash

set -e

# The entry scripts of earlier releases do not load the shared helpers
declare -F die >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

cat<<EOF

#######################################
#  INSTALL APP 
#######################################

EOF

package_manager_update_cmd=${package_manager_update_cmd:-"update"};

if [ -e /etc/redis.conf ]; then
 sed -i "s/bind .*/bind 127.0.0.1/g" /etc/redis.conf
 sed -r "/^save\s[0-9]+/d" -i /etc/redis.conf
 
 systemctl restart redis
fi

# Stop here when a service fails: the Document Server update would otherwise wait for RabbitMQ forever
for SVC in $package_services; do
		systemctl start "$SVC" || die "failed to start ${SVC}, see: systemctl status ${SVC}; journalctl -u ${SVC}"
		systemctl enable "$SVC"
done

# A running server applies the rules changed by install-preq.sh only after a reload, which a role created by the Docs install below needs too
if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
	systemctl reload postgresql || warn "could not reload PostgreSQL, see: systemctl status postgresql; journalctl -u postgresql"
	repair_docs_db_login
fi

if [ "$UPDATE" = "true" ] && [ "$CONTROL_PANEL_INSTALLED" = "true" ]; then
	${package_manager} -y ${package_manager_update_cmd} ${package_sysname}-controlpanel
fi

if [ "$UPDATE" = "true" ] && [ "$DOCUMENT_SERVER_INSTALLED" = "true" ]; then
	ds_pkg_installed_name=$(rpm -qa --qf '%{NAME}\n' | grep ${package_sysname}-documentserver);

	if [ "$INSTALLATION_TYPE" = "GROUPS" ]; then
		${package_manager} -y remove ${ds_pkg_installed_name}

		DOCUMENT_SERVER_INSTALLED="false"
	fi

	if [ "$INSTALLATION_TYPE" = "WORKSPACE" ]; then
		ds_pkg_name="${package_sysname}-documentserver";
	fi

	if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
		ds_pkg_name="${package_sysname}-documentserver-ee";
	fi

	if [ -n "$ds_pkg_name" ]; then
		if ! rpm -qi ${ds_pkg_name} &> /dev/null; then
			${package_manager} -y remove ${ds_pkg_installed_name}

			DOCUMENT_SERVER_INSTALLED="false"
		else
			${package_manager} -y ${package_manager_update_cmd} ${ds_pkg_name}	
		fi				
	fi
fi

# The new xmppserver and communityserver own /var/www/onlyoffice as root, the released ones as onlyoffice, and rpm refuses a new one next to the other's old one: with both installed they are updated in one transaction below
XMPP_UPDATE_WITH_COMMUNITY=""
if [ "$UPDATE" = "true" ] && [ "$XMPP_SERVER_INSTALLED" = "true" ]; then
    if [ "$INSTALLATION_TYPE" = "GROUPS" ]; then
		${package_manager} -y remove ${package_sysname}-xmppserver
		XMPP_SERVER_INSTALLED="false"
	elif [ "$COMMUNITY_SERVER_INSTALLED" = "true" ] && [ -n "$REV" ] && [ "$REV" != "7" ]; then
		XMPP_UPDATE_WITH_COMMUNITY="${package_sysname}-xmppserver"
	else
		${package_manager} -y ${package_manager_update_cmd} ${package_sysname}-xmppserver	
	fi	
fi

MYSQL_SERVER_HOST=${MYSQL_SERVER_HOST:-"localhost"}
MYSQL_SERVER_DB_NAME=${MYSQL_SERVER_DB_NAME:-"${package_sysname}"}
MYSQL_SERVER_USER=${MYSQL_SERVER_USER:-"root"}
MYSQL_SERVER_PASS=${MYSQL_SERVER_PASS:-"bbThb75KEvbxczk2019!"}
MYSQL_SERVER_PORT=${MYSQL_SERVER_PORT:-3306}

if [ "${MYSQL_FIRST_TIME_INSTALL}" = "true" ]; then
	MYSQL_TEMPORARY_ROOT_PASS="";

	if [ -f "/var/log/mysqld.log" ]; then
		MYSQL_TEMPORARY_ROOT_PASS=$(cat /var/log/mysqld.log | grep "temporary password" | rev | cut -d " " -f 1 | rev | tail -1);
	fi

	while ! mysqladmin ping -u root --silent; do
		sleep 1
	done

	if ! mysql "-u$MYSQL_SERVER_USER" "-p$MYSQL_SERVER_PASS" -e ";" >/dev/null 2>&1; then
		if [ -z $MYSQL_TEMPORARY_ROOT_PASS ]; then
		   MYSQL="mysql --connect-expired-password -u$MYSQL_SERVER_USER -D mysql";
		else
		   MYSQL="mysql --connect-expired-password -u$MYSQL_SERVER_USER -p${MYSQL_TEMPORARY_ROOT_PASS} -D mysql";
		fi

		MYSQL_AUTHENTICATION_PLUGIN=$($MYSQL -e "SHOW VARIABLES LIKE 'default_authentication_plugin';" -s | awk '{print $2}')
		MYSQL_AUTHENTICATION_PLUGIN=${MYSQL_AUTHENTICATION_PLUGIN:-caching_sha2_password}

		$MYSQL -e "ALTER USER '${MYSQL_SERVER_USER}'@'localhost' IDENTIFIED WITH ${MYSQL_AUTHENTICATION_PLUGIN} BY '${MYSQL_SERVER_PASS}'" >/dev/null 2>&1 \
		|| $MYSQL -e "UPDATE user SET plugin='${MYSQL_AUTHENTICATION_PLUGIN}', authentication_string=PASSWORD('${MYSQL_SERVER_PASS}') WHERE user='${MYSQL_SERVER_USER}' and host='localhost';"

		systemctl restart mysqld
	fi
# For UPDATE: migrate root from mysql_native_password to caching_sha2_password (removed in MySQL 8.4)
elif [ "$UPDATE" = "true" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
	DIR="/var/www/${package_sysname}/WebStudio"
	# The arguments may hold a password, so only the command name is printed
	wait_cmd() { for _ in $(seq 30); do "$@" >/dev/null 2>&1 && return; sleep 1; done; echo "Error: ${1} did not succeed within 30 seconds" >&2; return 1; }
	mysql_is_local() { [[ "$MYSQL_SERVER_HOST" =~ ^(localhost|127\.0\.0\.1)$ ]]; }
	# Stops the temporary server, which accepts any login, and starts the regular one, also after a failed migration
	restore_mysql_service() { kill "$MYSQLD_TMP_PID" 2>/dev/null || true; wait "$MYSQLD_TMP_PID" 2>/dev/null || true; systemctl start mysqld || true; }

	MYSQL_SERVER_HOST=$(grep -oP "Server=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	MYSQL_SERVER_DB_NAME=$(grep -oP "Database=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	MYSQL_SERVER_USER=$(grep -oP "User ID=[^\";]*" "$DIR/web.connections.config" | head -1 | cut -d'=' -f2);
	# The password may hold "=" and XML entities, whose semicolon does not end it
	MYSQL_SERVER_PASS=$(grep -oP 'Password=\K(&(amp|lt|gt|quot|apos);|[^";])*' "$DIR/web.connections.config" | head -1 | sed "s/&lt;/</g; s/&gt;/>/g; s/&quot;/\"/g; s/&apos;/'/g; s/&amp;/\&/g")

	if mysql_is_local && mysql -h"$MYSQL_SERVER_HOST" -u"$MYSQL_SERVER_USER" -p"$MYSQL_SERVER_PASS" -e ";" 2>&1 | grep -q "mysql_native_password"; then
		# A pending start job can cancel the stop, so repeat it until no mysqld is left
		timeout 60 bash -c "while pgrep -x mysqld >/dev/null; do systemctl stop mysqld 2>/dev/null || systemctl kill mysqld; sleep 1; done"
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

if [ "$INSTALLATION_TYPE" != "GROUPS" ] && [ "$DOCUMENT_SERVER_INSTALLED" = "false" ]; then
	export DS_PORT=${DS_PORT:-8083}
	DS_COMMON_NAME=${DS_COMMON_NAME:-ds}

	export JWT_ENABLED=${JWT_ENABLED:-true}
	export JWT_SECRET="$(random_string 32)"
	export JWT_HEADER="AuthorizationJwt"

	ds_configure_args=()
	ds_pkg_name="${package_sysname}-documentserver"
	if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
		# setup_docs_db would use a saved or a random password, Workspace keeps the default one
		DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}

		setup_docs_db "${DS_DB_HOST:-localhost}"

		ds_configure_args=(
			--databasehost "${DS_DB_HOST:-localhost}"
			--databasename "$DS_DB_NAME"
			--databaseuser "$DS_DB_USER"
			--databasepassword "$DS_DB_PWD"
			--amqphost "${DS_RABBITMQ_HOST:-localhost}"
			--amqpuser "${DS_RABBITMQ_USER:-guest}"
			--amqppassword "${DS_RABBITMQ_PWD:-guest}"
			--redishost "${DS_REDIS_HOST:-localhost}"
		)
		ds_pkg_name+="-ee"
	fi

	${package_manager} -y install "$ds_pkg_name"
	documentserver-configure.sh "${ds_configure_args[@]}"

	DOCUMENT_SERVER_INSTALLED="true"
fi

if [ "$CONTROL_PANEL_INSTALLED" = "false" ]; then

	export CONTROLPANEL_DB_PORT=${CONTROLPANEL_DB_PORT:-8082}

	${package_manager} -y install ${package_sysname}-controlpanel

	CONTROL_PANEL_INSTALLED="true";
fi

if [ "$UPDATE" = "true" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
	if [ -z "$REV" ] || [ "$REV" -eq "7" ]; then # hack
		ELASTIC_SEARCH_VERSION=$(rpm -qi elasticsearch | grep Version | tail -n1 | awk -F': ' '/Version/ {print $2}');
		if [ "${ELASTIC_SEARCH_VERSION}" != "7.16.3" ]; then
			ELASTIC_UPDATED_VERSION="elasticsearch-7.16.3-x86_64.rpm"
			curl -O ${ELASTICSEARCH_REPOSITORY:-https://artifacts.elastic.co/downloads/elasticsearch/}${ELASTIC_UPDATED_VERSION}
		fi
		if [ "${package_manager}" = "yum" ]; then
			{ ${package_manager} check-update ${package_sysname}-communityserver; COMMUNITY_CHECK_UPDATE=$?; } || true

			if [[ $COMMUNITY_CHECK_UPDATE -eq $UPDATE_AVAILABLE_CODE ]]; then
				yumdownloader ${package_sysname}-communityserver
				COMMUNITY_UPDATED_VERSION="${package_sysname}-communityserver*"
			fi
		elif [ "${package_manager}" = "apt-get" ]; then
			COMMUNITY_INSTALLED_VERSION=$(apt-cache policy ${package_sysname}-communityserver | awk 'NR==2{print $2}')
			COMMUNITY_LATEST_VERSION=$(apt-cache policy ${package_sysname}-communityserver | awk 'NR==3{print $2}')

			if [ "$COMMUNITY_INSTALLED_VERSION" != "$COMMUNITY_LATEST_VERSION" ]; then 
				if [ -z "${ELASTIC_UPDATED_VERSION}" ]; then
					ELASTIC_PACKAGE_REQUIRED="elasticsearch-7.16.3-x86_64.rpm"
					curl -O ${ELASTICSEARCH_REPOSITORY:-https://artifacts.elastic.co/downloads/elasticsearch/}${ELASTIC_PACKAGE_REQUIRED}
				fi
				apt-get install --reinstall --download-only -y $ELASTIC_PACKAGE_REQUIRED $ELASTIC_UPDATED_VERSION ${package_sysname}-communityserver
				mv -f /var/cache/apt/archives/${package_sysname}-communityserver_$COMMUNITY_LATEST_VERSION* ${package_sysname}-communityserver.rpm
				COMMUNITY_UPDATED_VERSION=${package_sysname}-communityserver.rpm
			fi
		fi
		if [ -n "${ELASTIC_UPDATED_VERSION}" ] || [ -n "${COMMUNITY_UPDATED_VERSION}" ]; then
			rpm -Uhv $ELASTIC_UPDATED_VERSION $COMMUNITY_UPDATED_VERSION
			rm -f $ELASTIC_PACKAGE_REQUIRED $ELASTIC_UPDATED_VERSION $COMMUNITY_UPDATED_VERSION
		fi
	else
		${package_manager} -y ${package_manager_update_cmd} ${package_sysname}-communityserver ${XMPP_UPDATE_WITH_COMMUNITY}
	fi
fi

# Answers the MySQL questions of a package's configure script and fails when the script does. communityserver-configure.sh and xmppserver-configure.sh ask only these four, in this order, and read nothing else from stdin
run_db_configure () {
	printf '%s\n' "${MYSQL_SERVER_HOST}" "${MYSQL_SERVER_DB_NAME}" "${MYSQL_SERVER_USER}" "${MYSQL_SERVER_PASS}" | "$1" || die "$1 failed"
}

if [ "$COMMUNITY_SERVER_INSTALLED" = "false" ]; then

	${package_manager} -y install ${package_sysname}-communityserver
	run_db_configure communityserver-configure.sh
	COMMUNITY_SERVER_INSTALLED="true";
fi

if [ "$INSTALLATION_TYPE" != "GROUPS" ] && [ "$XMPP_SERVER_INSTALLED" = "false" ]; then

	${package_manager} -y install ${package_sysname}-xmppserver
	run_db_configure xmppserver-configure.sh
	XMPP_SERVER_INSTALLED="true";
fi

NGINX_ROOT_DIR="/etc/nginx"
NGINX_WORKER_PROCESSES=${NGINX_WORKER_PROCESSES:-$(grep processor /proc/cpuinfo | wc -l)};
NGINX_WORKER_CONNECTIONS=${NGINX_WORKER_CONNECTIONS:-$(ulimit -n)};

sed 's/^worker_processes.*/'"worker_processes ${NGINX_WORKER_PROCESSES};"'/' -i ${NGINX_ROOT_DIR}/nginx.conf
sed 's/worker_connections.*/'"worker_connections ${NGINX_WORKER_CONNECTIONS};"'/' -i ${NGINX_ROOT_DIR}/nginx.conf

[ "${MAKESWAP}" != "true" ] || make_swap_on_low_memory /app_swapfile

if systemctl is-active --quiet firewalld; then
	firewall-cmd --permanent --zone=public --add-service=http
	firewall-cmd --permanent --zone=public --add-service=https
	systemctl restart firewalld.service
elif package_installed firewalld; then
	warn "firewalld is not running: allow the http and https services in it before you start it"
fi

systemctl restart nginx

repair_openssh_after_openssl_upgrade

echo ""
echo "$RES_INSTALL_SUCCESS"
echo "$RES_PROPOSAL"
echo "$RES_QUESTIONS"
echo ""
