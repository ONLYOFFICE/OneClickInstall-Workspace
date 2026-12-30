#!/bin/bash

# Steps for Community Server that are the same on DEB and RPM hosts, loaded after common/lib.sh

WEB_CONNECTIONS_CONFIG="/var/www/${package_sysname}/WebStudio/web.connections.config"

# Prints a value of the first connection string of Community Server: get_connection_value <name>
get_connection_value() {
    grep -oP "$1=[^\";]*" "${WEB_CONNECTIONS_CONFIG}" | head -1 | cut -d'=' -f2
}

# Sets the MYSQL_SERVER_* settings to those of the installed Community Server, for its migration and for a new XMPP server
read_community_server_connection() {
    MYSQL_SERVER_HOST=$(get_connection_value Server)
    MYSQL_SERVER_DB_NAME=$(get_connection_value Database)
    MYSQL_SERVER_USER=$(get_connection_value "User ID")
    # The password may hold "=" and XML entities, whose semicolon does not end it
    MYSQL_SERVER_PASS=$(grep -oP 'Password=\K(&(amp|lt|gt|quot|apos);|[^";])*' "${WEB_CONNECTIONS_CONFIG}" | head -1 | sed "s/&lt;/</g; s/&gt;/>/g; s/&quot;/\"/g; s/&apos;/'/g; s/&amp;/\&/g")
}

# Runs the MySQL client with a password that no command line shows. A password from ~/.my.cnf or ~/.mylogin.cnf would replace it, so the client gets no home directory: mysql_with_password <password> [mysql option]...
mysql_with_password() {
    local PASSWORD="$1"
    shift
    HOME=/nonexistent MYSQL_PWD="${PASSWORD}" mysql "$@"
}

# Runs the MySQL client with the login of Community Server: community_server_mysql <mysql option>...
community_server_mysql() {
    mysql_with_password "${MYSQL_SERVER_PASS}" -h"${MYSQL_SERVER_HOST}" -u"${MYSQL_SERVER_USER}" "$@"
}

# The root password that this installer gave MySQL, readable only by root and the portal, which has it in its settings: a run that follows a failed one needs it, because Community Server does not have it yet
MYSQL_PASSWORD_FILE="/etc/${package_sysname}/communityserver/.private/mysql-root-password"

read_saved_mysql_password() {
    cat "${MYSQL_PASSWORD_FILE}" 2>/dev/null || true
}

save_mysql_password() {
    install -d -m 700 "$(dirname "${MYSQL_PASSWORD_FILE}")"
    ( umask 077; printf '%s\n' "${MYSQL_SERVER_PASS}" > "${MYSQL_PASSWORD_FILE}" )
}

# Sets MYSQL_SERVER_PASS to the first password that MySQL accepts: the given one, the saved one or another candidate: find_mysql_password [candidate]...
find_mysql_password() {
    local PASSWORD
    for PASSWORD in "${MYSQL_SERVER_PASS:-}" "$(read_saved_mysql_password)" "$@"; do
        # Over TCP, as Community Server connects: a socket login of root may accept any password
        if [ -n "${PASSWORD}" ] && MYSQL_SERVER_PASS="${PASSWORD}" community_server_mysql -e ";" >/dev/null 2>&1; then
            MYSQL_SERVER_PASS="${PASSWORD}"
            return 0
        fi
    done
    return 1
}

# Repeats a command for up to 30 seconds until it succeeds
wait_cmd() {
    local ATTEMPT
    for ATTEMPT in {1..30}; do
        ! "$@" >/dev/null 2>&1 || return 0
        sleep 1
    done
    echo "Error: ${1} did not succeed within ${ATTEMPT} seconds" >&2
    return 1
}

# Stops the temporary server, which accepts any login, and starts the regular one, also after a failed migration
restore_mysql_service() {
    kill "${MYSQLD_TMP_PID}" 2>/dev/null || true
    wait "${MYSQLD_TMP_PID}" 2>/dev/null || true
    systemctl start "${MYSQL_SERVICE}" || true
}

# Sets the same password again with caching_sha2_password for every account of the user
change_mysql_password_plugin() {
    local SQL_PASSWORD ACCOUNT ACCOUNTS=""
    SQL_PASSWORD=${MYSQL_SERVER_PASS//\\/\\\\}
    SQL_PASSWORD=${SQL_PASSWORD//\'/\'\'}
    while IFS= read -r ACCOUNT; do
        ACCOUNTS+="${ACCOUNTS:+, }${ACCOUNT} IDENTIFIED WITH caching_sha2_password BY '${SQL_PASSWORD}'"
    done < <(mysql -uroot -NBr -e "SELECT CONCAT(QUOTE(User), '@', QUOTE(Host)) FROM mysql.user WHERE User='${MYSQL_SERVER_USER}' AND plugin='mysql_native_password';")
    # One statement changes all the accounts or none, so a failure leaves nobody without a password; stdin keeps it off the command line
    mysql -uroot <<< "FLUSH PRIVILEGES; ALTER USER ${ACCOUNTS};"
}

# Earlier versions of this migration restored the password of only one account of the user, and they changed only a local server
warn_about_empty_mysql_passwords() {
    local ACCOUNTS CONDITION="User='${MYSQL_SERVER_USER}' AND plugin='caching_sha2_password' AND authentication_string=''"
    [ -n "${MYSQL_SERVER_PASS}" ] || return 0
    ACCOUNTS=$(community_server_mysql -NBe "SELECT CONCAT(User, '@', Host) FROM mysql.user WHERE ${CONDITION};" 2>/dev/null) || \
        warn "could not check the MySQL accounts of ${MYSQL_SERVER_USER} for empty passwords, as a MySQL administrator run: SELECT User, Host FROM mysql.user WHERE ${CONDITION}"
    [ -z "${ACCOUNTS}" ] || warn "these MySQL accounts have no password, set one with ALTER USER: ${ACCOUNTS//$'\n'/ }"
}

# Moves the accounts of Community Server from mysql_native_password, which MySQL 8.4 removed, to caching_sha2_password, after read_community_server_connection: migrate_mysql_accounts <MySQL service>
migrate_mysql_accounts() {
    MYSQL_SERVICE="$1"
    [[ "${MYSQL_SERVER_HOST}" =~ ^(localhost|127\.0\.0\.1)$ ]] || return 0

    if community_server_mysql -e ";" 2>&1 | grep -q "mysql_native_password"; then
        # A pending start job can cancel the stop, so repeat it until no mysqld is left
        timeout 60 bash -c "while pgrep -x mysqld >/dev/null; do systemctl stop ${MYSQL_SERVICE} 2>/dev/null || systemctl kill ${MYSQL_SERVICE}; sleep 1; done"
        (
            mysqld --user=mysql --skip-grant-tables --skip-networking &
            MYSQLD_TMP_PID=$!
            trap restore_mysql_service EXIT
            { wait_cmd mysqladmin ping --silent && kill -0 "${MYSQLD_TMP_PID}" 2>/dev/null; } || die "temporary mysqld failed to start"
            change_mysql_password_plugin
        )
        wait_cmd community_server_mysql -e ";"
    fi

    warn_about_empty_mysql_passwords
}

# Installs the gem of god, which watches the services of Community Server; for Ruby 3 it has another name
install_god_gem() {
    command -v god >/dev/null 2>&1 || gem install --bindir /usr/bin "$(ruby -e 'puts RUBY_VERSION > "3" ? "resurrected_god" : "god"')" --no-document
}

# Gives Elasticsearch 15 minutes to start, as its packages do since 7.17.8: 7.16.3 has 75 seconds, and on a slow host systemd stops it before it is ready. A later drop-in, such as override.conf of systemctl edit, still wins
extend_elasticsearch_timeout() {
    local DROP_IN_DIR="/etc/systemd/system/elasticsearch.service.d"
    mkdir -p "${DROP_IN_DIR}"
    printf '%s\n' "[Service]" "TimeoutStartSec=900" > "${DROP_IN_DIR}/10-startup-timeout.conf"
    systemctl daemon-reload
}

# Gives nginx a worker per CPU core and as many connections as open files, unless the environment has other numbers
limit_nginx_workers() {
    sed -i -e "s/^worker_processes.*/worker_processes ${NGINX_WORKER_PROCESSES:-$(grep -c processor /proc/cpuinfo)};/" \
        -e "s/worker_connections.*/worker_connections ${NGINX_WORKER_CONNECTIONS:-$(ulimit -n)};/" /etc/nginx/nginx.conf
}
