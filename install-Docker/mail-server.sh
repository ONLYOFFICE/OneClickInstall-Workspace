#!/bin/bash

# The container of ONLYOFFICE Mail Server

# This file marks a copy of the mail database that no new container uses yet, so an update after a failed or interrupted one copies it again
MAIL_DATABASE_COPY_FILE="${BASE_DIR}/mysql/.private/mail-database-copy"

pull_mail_server() {
    pull_component MAIL mailserver "${MAIL_VERSION}"
}

# Before a new installation: asks for the mail domain that --maildomain does not give and checks the host. Without a domain Mail Server is not installed
prepare_mail_server() {
    [ -n "${MAIL_DOMAIN_NAME}" ] || ask_mail_domain
    if [ -z "${MAIL_DOMAIN_NAME}" ]; then
        INSTALL_MAIL_SERVER="false"
        return
    fi
    [ "${SKIP_DOMAIN_CHECK}" = "true" ] || check_domain
    [ "${DIST}" != "Debian" ] || check_vsyscall
}

ask_mail_domain() {
    if [ "${NON_INTERACTIVE}" = "true" ]; then
        echo "Mail Server is skipped: --maildomain is required in non-interactive mode"
        return
    fi
    ask_yes_no "Install ONLYOFFICE Mail Server" || return 0
    while [ -z "${MAIL_DOMAIN_NAME}" ]; do
        # A closed stdin would repeat the question forever
        read -r -p "Enter mail domain for ONLYOFFICE Mail Server: " MAIL_DOMAIN_NAME || [ -n "${MAIL_DOMAIN_NAME}" ] || { echo; die "no answer on stdin, pass --maildomain"; }
    done
}

# Exits when the mail domain does not lead to this host
check_domain() {
    local EXTERNAL_IP
    install_command dig dnsutils bind-utils
    install_command host bind9-host bind-utils
    # Without a connection dig prints its error instead of the address
    EXTERNAL_IP=$(dig +short myip.opendns.com @resolver1.opendns.com | grep -E '^[0-9.]+$')
    if [ -z "${EXTERNAL_IP}" ]; then
        echo "Could not determine the external ip of the current server"
    elif ! host "${MAIL_DOMAIN_NAME}" | grep -qwF -- "${EXTERNAL_IP}"; then
        die "${MAIL_DOMAIN_NAME} is not linked to the ${EXTERNAL_IP} address. Please check your A-record."
    fi
}

# Debian turns vsyscall off in its kernels since 4.18, the CentOS 6 programs of Mail Server need it
check_vsyscall() {
    if version_at_least "${KERNEL%%[!0-9.]*}" 4.18 && ! grep -q vsyscall /proc/self/maps; then
        die "vsyscall is required for the Mail Server to work correctly. Please use this instruction https://helpcenter.onlyoffice.com/server/docker/mail/enabling-vsyscall-on-debian.aspx"
    fi
}

check_mail_server() {
    if [ -z "$(get_container_id "${MAIL_CONTAINER_NAME}")" ]; then
        RESTART_COMMUNITY_SERVER="true"
    elif [ "${UPDATE}" = "true" ]; then
        [ -n "${MYSQL_HOST}" ] || ! mail_server_has_database || MOVE_MAIL_SERVER_DATABASE="true"
        ! mail_server_is_outdated || check_data_folder "${MAIL_CONTAINER_NAME}" "${BASE_DIR}/MailServer/data:/var/vmail"
    fi
}

install_mail_server() {
    local MAIL_SERVER_ID
    MAIL_SERVER_ID=$(get_container_id "${MAIL_CONTAINER_NAME}")
    if [ -n "${MAIL_SERVER_ID}" ]; then
        if component_is_outdated MAIL && keeps_mail_database_apart; then
            warn "${MAIL_CONTAINER_NAME} is not updated: it has its own database, which the installer cannot copy to ${MYSQL_HOST}"
            start_old_mail_server || report_failed_start "ONLYOFFICE MAIL SERVER"
            return
        fi
        if ! mail_server_is_outdated; then
            start_installed_container "ONLYOFFICE MAIL SERVER" "${MAIL_SERVER_ID}"
            ! mail_server_has_database || start_old_mail_server || report_failed_start "ONLYOFFICE MAIL SERVER"
            return
        fi
        MAIL_DOMAIN_NAME=$(get_mail_domain)
        [ -n "${MAIL_DOMAIN_NAME}" ] || die "the domain of ${MAIL_CONTAINER_NAME} could not be read"
        if [ "${MOVE_MAIL_SERVER_DATABASE}" = "true" ] && ! move_mail_server_database; then
            # Only the old container has all the mailboxes, so it goes on working. The update goes on too: Community Server may have moved its database already
            warn "${MAIL_CONTAINER_NAME} is not updated, because its database could not be copied to ${MYSQL_CONTAINER_NAME}. The next update tries it again"
            start_old_mail_server
            MOVE_MAIL_SERVER_DATABASE="false"
            START_FAILED="true"
            return
        fi
        remove_mail_server
    fi
    if [ -n "${MAIL_DOMAIN_NAME}" ]; then
        run_mail_server
        rm -f "${MAIL_DATABASE_COPY_FILE}"
        if [ "${MOVE_MAIL_SERVER_DATABASE}" = "true" ] && [ "${INSTALL_COMMUNITY_SERVER}" != "true" ] && [ -n "$(get_container_id "${COMMUNITY_CONTAINER_NAME}")" ]; then
            warn "${COMMUNITY_CONTAINER_NAME} still has the old address of the mail database, run the update again with ONLYOFFICE Community Server"
        fi
    else
        echo "mail domain is not specified."
    fi
}

# Prints the domain of the installed container: it was started with -h <domain>, old Docker versions split it into two settings
get_mail_domain() {
    docker inspect --type=container --format='{{.Config.Hostname}}{{with .Config.Domainname}}.{{.}}{{end}}' "${MAIL_CONTAINER_NAME}"
}

# An update brings another image or moves the database out of the container
mail_server_is_outdated() {
    [ "${MOVE_MAIL_SERVER_DATABASE}" = "true" ] || { component_is_outdated MAIL && ! keeps_mail_database_apart; }
}

# Succeeds when the container of Mail Server has the database: it does not know the address of a database server and MySQL has no whole copy. Old versions and the one that Control Panel installs without the MySQL container are like this
mail_server_has_database() {
    [ -z "$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_SERVER)" ] && ! mail_database_exists
}

# Succeeds when the database stays in the container, because the installer cannot copy it to a server on another host
keeps_mail_database_apart() {
    [ -n "${MYSQL_HOST}" ] && mail_server_has_database
}

mail_database_exists() {
    [ ! -f "${MAIL_DATABASE_COPY_FILE}" ] && mysql_client -s -N -e "show databases;" 2>/dev/null | grep -qxF -- "${MYSQL_MAIL_DATABASE}"
}

stop_mail_server_database() {
    docker exec "${MAIL_CONTAINER_NAME}" service mysqld stop || echo "${MAIL_CONTAINER_NAME} mysqld service could not be stopped correctly."
}

remove_mail_server() {
    warn_about_lost_data "${MAIL_CONTAINER_NAME}" /var/lib/mysql
    stop_mail_server_database
    remove_container "${MAIL_CONTAINER_NAME}"
}

# Waits for the MySQL server in a container, which answers a wrong password too: wait_for_database <container>
wait_for_database() {
    local ATTEMPTS=60
    until docker exec "$1" mysqladmin -h 127.0.0.1 ping >/dev/null 2>&1; do
        ATTEMPTS=$((ATTEMPTS - 1))
        [ "${ATTEMPTS}" -gt 0 ] || { echo "the database server in $1 does not answer" >&2; return 1; }
        echo "wait for the database server in $1"
        sleep 5
    done
}

# Starts Mail Server that has its own database: the image starts the database only in a new container, after a restart it waits for it forever
start_old_mail_server() {
    docker start "${MAIL_CONTAINER_NAME}" && docker exec "${MAIL_CONTAINER_NAME}" service mysqld start
}

# Runs a program of MySQL in the old Mail Server: mail_server_mysql <password> <program> [argument]...
mail_server_mysql() {
    docker exec "${MAIL_CONTAINER_NAME}" "$2" -u "${MYSQL_ROOT_USER}" -p"$1" "${@:3}"
}

# Copies the database of an old Mail Server to the MySQL container, fails when there is no whole copy after it
move_mail_server_database() {
    local MAIL_PASSWORD DATABASES=""
    wait_for_database "${MYSQL_CONTAINER_NAME}" || return 1
    [ ! -f "${MAIL_DATABASE_COPY_FILE}" ] || mysql_client -e "DROP DATABASE IF EXISTS \`${MYSQL_MAIL_DATABASE}\`" || return 1
    # MySQL that did not run at the check could not tell that it has the database, which the copy would replace
    DATABASES=$(mysql_client -s -N -e "show databases;") || return 1
    if grep -qxF -- "${MYSQL_MAIL_DATABASE}" <<< "${DATABASES}"; then
        echo "${MYSQL_MAIL_DATABASE} database is already in ${MYSQL_CONTAINER_NAME}"
        return
    fi
    start_old_mail_server || return 1
    wait_for_database "${MAIL_CONTAINER_NAME}" || return 1
    # The password that the image takes, then the given one: root of this database is not the user of the MySQL container
    MAIL_PASSWORD=$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_PASSWD)
    for MAIL_PASSWORD in "${MAIL_PASSWORD:-${MYSQL_MAIL_DEFAULT_PASSWORD}}" "${MYSQL_MAIL_ROOT_PASSWORD}"; do
        DATABASES=$(mail_server_mysql "${MAIL_PASSWORD}" mysql -s -N -e "show databases;") && break
    done
    [ -n "${DATABASES}" ] || { echo "the databases of ${MAIL_CONTAINER_NAME} could not be read, pass the password of ${MYSQL_ROOT_USER} there with --mysqlmailpassword" >&2; return 1; }
    if ! grep -qxF -- "${MYSQL_MAIL_DATABASE}" <<< "${DATABASES}"; then
        echo "${MYSQL_MAIL_DATABASE} database does not exist in ${MAIL_CONTAINER_NAME}, check --mysqlmaildatabase" >&2
        return 1
    fi
    echo "copying the ${MYSQL_MAIL_DATABASE} database from ${MAIL_CONTAINER_NAME} to ${MYSQL_CONTAINER_NAME}"
    touch "${MAIL_DATABASE_COPY_FILE}" || return 1
    # With --databases the dump also creates the database, with its character set
    mail_server_mysql "${MAIL_PASSWORD}" mysqldump --hex-blob --databases "${MYSQL_MAIL_DATABASE}" | mysql_client
    [ "${PIPESTATUS[*]}" = "0 0" ]
}

run_mail_server() {
    local MYSQL_SERVER MAIL_PORT HOST_IP ARGS=(--init --privileged)
    MYSQL_SERVER=$(get_mysql_host)

    for MAIL_PORT in "${MAIL_PORTS[@]}"; do
        ARGS+=(-p "${MAIL_PORT}:${MAIL_PORT}")
    done
    if [ -n "${PUBLISHED_MAIL_API_PORT}" ]; then
        ARGS+=(-p "${PUBLISHED_MAIL_API_PORT}:8081")
        for HOST_IP in $(hostname -i | grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b'); do
            ARGS+=(--add-host="${MAIL_DOMAIN_NAME}:${HOST_IP}")
        done
    fi
    # Without a database server the container uses its own one
    if [ -n "${MYSQL_SERVER}" ]; then
        ARGS+=(-e "MYSQL_SERVER=${MYSQL_SERVER}"
               -e "MYSQL_SERVER_PORT=$(get_mysql_port)"
               -e "MYSQL_ROOT_USER=${MYSQL_ROOT_USER}"
               -e "MYSQL_ROOT_PASSWD=${MYSQL_ROOT_PASSWORD}"
               -e "MYSQL_SERVER_DB_NAME=${MYSQL_MAIL_DATABASE}")
    fi
    ARGS+=(-v "${BASE_DIR}/MailServer/data:/var/vmail"
           -v "${BASE_DIR}/MailServer/data/certs:/etc/pki/tls/mailserver"
           -v "${BASE_DIR}/MailServer/logs:/var/log"
           -h "${MAIL_DOMAIN_NAME}")
    start_new_container "ONLYOFFICE MAIL SERVER" "${MAIL_CONTAINER_NAME}" "${ARGS[@]}" "${MAIL_IMAGE_NAME}:${MAIL_VERSION}"
}
