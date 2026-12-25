#!/bin/bash

# The database container: MySQL of Community Server and Mail Server

# An installed database keeps its version, another one may not read its files
pull_mysql_server() {
    local VERSION_FILE="${BASE_DIR}/mysql/.private/${MYSQL_DATABASE}.version" INSTALLED_VERSION
    if [ -f "${VERSION_FILE}" ]; then
        INSTALLED_VERSION=$(cat "${VERSION_FILE}")
    else
        # MySQL writes to its log: ready for connections. Version: '8.4.0'
        INSTALLED_VERSION=$(sed -n "s/.*Version: '\([0-9][0-9.]*\).*/\1/p" "${BASE_DIR}/mysql/logs/error.log" 2>/dev/null | head -n 1)
    fi
    [ -n "${INSTALLED_VERSION}" ] || [ "${UPDATE}" != "true" ] || INSTALLED_VERSION="${COMMUNITY_MYSQL_VERSION}"
    MYSQL_VERSION="${INSTALLED_VERSION:-${MYSQL_VERSION}}"
    echo "${MYSQL_VERSION}" > "${VERSION_FILE}"
    pull_component MYSQL mysql "" "${MYSQL_VERSION}"
}

# Community Server of old versions had the database in its own container, an update moves it out
check_mysql_server() {
    [ "${UPDATE}" != "true" ] || [ -n "$(get_container_id "${MYSQL_CONTAINER_NAME}")" ] || MOVE_COMMUNITY_SERVER_DATABASE="true"
}

install_mysql_server() {
    local MYSQL_SERVER_ID
    MYSQL_SERVER_ID=$(get_container_id "${MYSQL_CONTAINER_NAME}")
    if [ -n "${MYSQL_SERVER_ID}" ]; then
        restart_mysql_server "${MYSQL_SERVER_ID}"
        return
    fi
    write_mysql_config
    write_mysql_users
    [ -f "${BASE_DIR}/mysql/logs/error.log" ] || chown 999:999 "${BASE_DIR}/mysql/logs"
    if [ "${MOVE_COMMUNITY_SERVER_DATABASE}" = "true" ]; then
        echo "copying ${MYSQL_DATABASE} database mysql files"
        cp -rf "${BASE_DIR}/CommunityServer/mysql/." "${BASE_DIR}/mysql/data"
    fi
    run_mysql_server
    [ "${MOVE_COMMUNITY_SERVER_DATABASE}" != "true" ] || change_mysql_credentials
}

# Restarts the installed container, so it reads its corrected config: restart_mysql_server <container ID>
restart_mysql_server() {
    local CONFIG_FILE="${BASE_DIR}/mysql/conf.d/${PRODUCT}.cnf"
    echo "ONLYOFFICE MYSQL SERVER is already installed."
    if ! version_at_least "${MYSQL_VERSION}" 8; then
        if grep -q "tls_version" "${CONFIG_FILE}"; then
            sed -i "s/tls_version.*/tls_version = TLSv1.2/" "${CONFIG_FILE}"
        else
            echo "tls_version = TLSv1.2" >> "${CONFIG_FILE}"
            echo "" > "${BASE_DIR}/CommunityServer/data/.private/release_date"
        fi
    fi
    if ! docker restart "$1"; then
        report_failed_start "ONLYOFFICE MYSQL SERVER"
        # Without MySQL the update would remove containers that may still hold their own databases
        [ "${UPDATE}" != "true" ] || exit 1
    fi
}

write_mysql_config() {
    local CONFIG_FILE="${BASE_DIR}/mysql/conf.d/${PRODUCT}.cnf"
    [ ! -f "${CONFIG_FILE}" ] || return 0
    {
        cat <<'CONFIG'
[mysqld]
sql_mode = 'NO_ENGINE_SUBSTITUTION'
max_connections = 1000
max_allowed_packet = 1048576000
group_concat_max_len = 2048
log-error = /var/log/mysql/error.log
CONFIG
        version_at_least "${MYSQL_VERSION}" 8 || echo "tls_version = TLSv1.2"
        echo "loose_mysql_native_password=ON"
    } > "${CONFIG_FILE}"
    chmod 0644 "${CONFIG_FILE}"
}

# The image runs this file when it creates the database
write_mysql_users() {
    local USERS_FILE="${BASE_DIR}/mysql/initdb/setup.sql"
    [ ! -f "${USERS_FILE}" ] || return 0
    cat > "${USERS_FILE}" <<USERS
CREATE USER '${MYSQL_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_PASSWORD}';
CREATE USER '${MYSQL_MAIL_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_MAIL_ROOT_PASSWORD}';
ALTER USER 'root'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_ROOT_USER}'@'%';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_USER}'@'%';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_MAIL_USER}'@'%';
FLUSH PRIVILEGES;
USERS
}

run_mysql_server() {
    local ARGS=(--name "${MYSQL_CONTAINER_NAME}")
    [ "${USE_AS_EXTERNAL_SERVER}" != "true" ] || ARGS+=(-p 3306:3306)
    ARGS+=(-v "${BASE_DIR}/mysql/conf.d:/etc/mysql/conf.d"
           -v "${BASE_DIR}/mysql/data:/var/lib/mysql"
           -v "${BASE_DIR}/mysql/initdb:/docker-entrypoint-initdb.d"
           -v "${BASE_DIR}/mysql/logs:/var/log/mysql"
           -e "MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD}"
           -e "MYSQL_DATABASE=${MYSQL_DATABASE}")

    if ! run_container "${ARGS[@]}" "${MYSQL_IMAGE_NAME}:${MYSQL_VERSION}"; then
        report_failed_start "ONLYOFFICE MYSQL SERVER"
        if [ "${UPDATE}" = "true" ]; then
            # Without this container the next update copies the database files again
            docker rm -f "${MYSQL_CONTAINER_NAME}" >/dev/null 2>&1
            exit 1
        fi
    fi
    [ -n "$(get_container_id "${MYSQL_CONTAINER_NAME}")" ] || die "ONLYOFFICE MYSQL SERVER not installed."
}

# The copied database has other users and passwords
change_mysql_credentials() {
    until docker exec "${MYSQL_CONTAINER_NAME}" mysqladmin ping --silent; do
        echo "wait for ${MYSQL_CONTAINER_NAME}"
        sleep 5
    done
    docker exec "${MYSQL_CONTAINER_NAME}" mysqladmin password "${MYSQL_ROOT_PASSWORD}"
    mysql_client < "${BASE_DIR}/mysql/initdb/setup.sql"
}

# Runs the client in the MySQL container as the root user: mysql_client [mysql argument]...
# shellcheck disable=SC2120 # mail-server.sh passes the arguments
mysql_client() {
    docker exec -i "${MYSQL_CONTAINER_NAME}" mysql -u "${MYSQL_ROOT_USER}" -p"${MYSQL_ROOT_PASSWORD}" "$@"
}

# Prints the host of the database: the container of this installer when there is one, else the external host
get_mysql_host() {
    if [ -n "$(get_container_id "${MYSQL_CONTAINER_NAME}")" ]; then
        echo "${MYSQL_CONTAINER_NAME}"
    else
        echo "${MYSQL_HOST}"
    fi
}
