#!/bin/bash

# The database container: MySQL of Community Server and Mail Server

# The image runs this file when it creates the database
MYSQL_USERS_FILE="${BASE_DIR}/mysql/initdb/setup.sql"
MYSQL_USERS_CREATED="false"

# Prints the password that the database was created with: get_saved_password <user>
get_saved_password() {
    sed -nE "s/^(CREATE|ALTER) USER '$1'@.* BY '(.*)';\$/\2/p" "${MYSQL_USERS_FILE}" 2>/dev/null | head -n 1
}

# Sets the database of Mail Server. The installed Community Server knows the one of the same Mail Server on another host, but its password must not reach a different host
set_mail_database() {
    local INSTALLED_HOST
    INSTALLED_HOST=$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_DB_HOST)
    if [ -z "${MAIL_SERVER_API_HOST}" ]; then
        # The second user of the file
        MYSQL_MAIL_USER="${MYSQL_MAIL_USER:-$(sed -nE "s/^CREATE USER '(.*)'@.*/\1/p" "${MYSQL_USERS_FILE}" 2>/dev/null | sed -n 2p)}"
    elif [ "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_API_HOST)" = "${MAIL_SERVER_API_HOST}" ] && [ "${MAIL_SERVER_DB_HOST:-${INSTALLED_HOST}}" = "${INSTALLED_HOST}" ]; then
        MAIL_SERVER_DB_HOST="${INSTALLED_HOST}"
        inherit_setting MYSQL_MAIL_DATABASE "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_DB_NAME
        inherit_setting MYSQL_MAIL_USER "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_DB_USER
        inherit_setting MYSQL_MAIL_ROOT_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_DB_PASS
    fi
    MYSQL_MAIL_DATABASE="${MYSQL_MAIL_DATABASE:-${PRODUCT}_mailserver}"
    MYSQL_MAIL_USER="${MYSQL_MAIL_USER:-mail_admin}"
}

# On an update restore_settings has already taken the passwords of the installed containers; otherwise the command line wins, then come these containers and the saved passwords. Only a new database gets random ones, an older one without them has the former defaults
set_mysql_passwords() {
    local INSTALLED_HOST DATABASE_FOLDERS=("${BASE_DIR}/mysql/data")
    pause_xtrace
    INSTALLED_HOST=$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_HOST)
    INSTALLED_HOST="${INSTALLED_HOST:-$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_SERVER)}"
    # The passwords of one database must not reach another host
    if [ "${MYSQL_HOST:-${INSTALLED_HOST}}" = "${INSTALLED_HOST}" ]; then
        inherit_setting MYSQL_ROOT_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_ROOT_PASSWORD
        inherit_setting MYSQL_ROOT_PASSWORD "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_PASSWD
        inherit_setting MYSQL_ROOT_PASSWORD "${MYSQL_CONTAINER_NAME}" MYSQL_ROOT_PASSWORD
        inherit_setting MYSQL_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_PASS
    fi
    # The file has only the passwords of the database that this installer creates
    if [ -z "${MYSQL_HOST}" ]; then
        MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-$(get_saved_password root)}"
        MYSQL_PASSWORD="${MYSQL_PASSWORD:-$(get_saved_password "${MYSQL_USER}")}"
        [ -n "${MAIL_SERVER_API_HOST}" ] || MYSQL_MAIL_ROOT_PASSWORD="${MYSQL_MAIL_ROOT_PASSWORD:-$(get_saved_password "${MYSQL_MAIL_USER}")}"
    fi

    # An update moves the database out of the folder of an old Community Server, so that one is not new either. A folder may be a link to another disk
    [ "${UPDATE}" != "true" ] || DATABASE_FOLDERS+=("${BASE_DIR}/CommunityServer/mysql")
    if [ -z "${MYSQL_HOST}$(get_container_id "${MYSQL_CONTAINER_NAME}")" ] && [ ! -f "${MYSQL_USERS_FILE}" ] && [ -z "$(find -H "${DATABASE_FOLDERS[@]}" -mindepth 1 -print -quit 2>/dev/null)" ]; then
        MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-$(random_string 32)}"
        MYSQL_PASSWORD="${MYSQL_PASSWORD:-$(random_string 32)}"
        # Control Panel connects the Mail Server that it installs with the default password of this user, so that one changes only when the database is open to other hosts
        ! mysql_is_published || MYSQL_MAIL_ROOT_PASSWORD="${MYSQL_MAIL_ROOT_PASSWORD:-$(random_string 32)}"
    fi
    MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-${MYSQL_ROOT_DEFAULT_PASSWORD}}"
    MYSQL_PASSWORD="${MYSQL_PASSWORD:-${MYSQL_DEFAULT_PASSWORD}}"
    MYSQL_MAIL_ROOT_PASSWORD="${MYSQL_MAIL_ROOT_PASSWORD:-${MYSQL_MAIL_DEFAULT_PASSWORD}}"
    resume_xtrace
}

# Only a Community Server on another host needs the database of the Mail Server installed here
mysql_is_published() {
    [ -z "${MYSQL_HOST}" ] && [ -n "${PUBLISHED_MAIL_API_PORT}" ] && [ "${INSTALL_COMMUNITY_SERVER}" != "true" ]
}

print_mysql_message() {
    [ "${MYSQL_USERS_CREATED}" = "true" ] || return 0
    printf '\nThe MySQL users and their passwords are saved in %s\n' "${MYSQL_USERS_FILE}"
    ! mysql_is_published || echo "Pass the password of ${MYSQL_MAIL_USER} with --mysqlmailpassword to the installation of Community Server that uses this Mail Server."
}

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
    [ -n "${MYSQL_SERVER_ID}" ] || write_mysql_users
    # The MySQL user of the image has this ID; earlier installers let every user of the host read the passwords
    [ ! -f "${MYSQL_USERS_FILE}" ] || { chown 999:999 "${MYSQL_USERS_FILE}" && chmod 600 "${MYSQL_USERS_FILE}"; }
    if [ -n "${MYSQL_SERVER_ID}" ]; then
        restart_mysql_server "${MYSQL_SERVER_ID}"
        return
    fi
    write_mysql_config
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

write_mysql_users() {
    [ ! -f "${MYSQL_USERS_FILE}" ] || return 0
    MYSQL_USERS_CREATED="true"
    ( umask 077; cat > "${MYSQL_USERS_FILE}" ) <<USERS
CREATE USER '${MYSQL_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_PASSWORD}';
CREATE USER '${MYSQL_MAIL_USER}'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_MAIL_ROOT_PASSWORD}';
ALTER USER 'root'@'%' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_ROOT_USER}'@'%';
GRANT ALL PRIVILEGES ON *.* TO '${MYSQL_USER}'@'%';
GRANT ALL PRIVILEGES ON \`${MYSQL_MAIL_DATABASE}\`.* TO '${MYSQL_MAIL_USER}'@'%';
FLUSH PRIVILEGES;
USERS
    # Control Panel gives the default name to the database of the Mail Server that it installs
    [ "${MYSQL_MAIL_DATABASE}" = "${PRODUCT}_mailserver" ] ||
        echo "GRANT ALL PRIVILEGES ON \`${PRODUCT}_mailserver\`.* TO '${MYSQL_MAIL_USER}'@'%';" >> "${MYSQL_USERS_FILE}"
}

run_mysql_server() {
    local ARGS=(--name "${MYSQL_CONTAINER_NAME}")
    ! mysql_is_published || ARGS+=(-p 3306:3306)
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
    mysql_client < "${MYSQL_USERS_FILE}"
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
