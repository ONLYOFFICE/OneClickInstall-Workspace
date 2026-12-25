#!/bin/bash

# The container of ONLYOFFICE Mail Server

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
        # Mail Server of old versions had the database in its own container, later ones know the address of the database server
        [ -n "${MYSQL_HOST}" ] || [ -n "$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_SERVER)" ] || mail_database_exists || MOVE_MAIL_SERVER_DATABASE="true"
        ! mail_server_is_outdated || check_data_folder "${MAIL_CONTAINER_NAME}" "${BASE_DIR}/MailServer/data:/var/vmail"
    fi
}

install_mail_server() {
    local MAIL_SERVER_ID
    MAIL_SERVER_ID=$(get_container_id "${MAIL_CONTAINER_NAME}")
    if [ -n "${MAIL_SERVER_ID}" ]; then
        if ! mail_server_is_outdated; then
            start_installed_container "ONLYOFFICE MAIL SERVER" "${MAIL_SERVER_ID}"
            return
        fi
        MAIL_DOMAIN_NAME=$(get_mail_domain)
        [ -n "${MAIL_DOMAIN_NAME}" ] || die "the domain of ${MAIL_CONTAINER_NAME} could not be read"
        remove_mail_server
    fi
    if [ -n "${MAIL_DOMAIN_NAME}" ]; then
        run_mail_server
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
    [ "${MOVE_MAIL_SERVER_DATABASE}" = "true" ] || component_is_outdated MAIL
}

mail_database_exists() {
    docker exec -i "${MYSQL_CONTAINER_NAME}" mysql -s -N -u "${MYSQL_ROOT_USER}" -p"${MYSQL_ROOT_PASSWORD}" -e "show databases;" 2>/dev/null | grep -qsw "${MYSQL_MAIL_DATABASE}"
}

stop_mail_server_database() {
    docker exec "${MAIL_CONTAINER_NAME}" service mysqld stop || echo "${MAIL_CONTAINER_NAME} mysqld service could not be stopped correctly."
}

remove_mail_server() {
    warn_about_lost_data "${MAIL_CONTAINER_NAME}" /var/lib/mysql
    [ "${MOVE_MAIL_SERVER_DATABASE}" != "true" ] || move_mail_server_database
    stop_mail_server_database
    remove_container "${MAIL_CONTAINER_NAME}"
}

move_mail_server_database() {
    if ! docker exec -itd "${MAIL_CONTAINER_NAME}" mysql -s -N -u "${MYSQL_ROOT_USER}" -p"${MYSQL_MAIL_ROOT_PASSWORD}" -e "show databases;" 2>/dev/null | grep -qsw "${MYSQL_MAIL_DATABASE}"; then
        echo "${MYSQL_MAIL_DATABASE} database does not exist in ${MAIL_CONTAINER_NAME}"
        return
    fi
    docker exec -itd "${MAIL_CONTAINER_NAME}" mysqladmin -u "${MYSQL_ROOT_USER}" -p"${MYSQL_MAIL_ROOT_PASSWORD}" status ||
        die "${MAIL_CONTAINER_NAME} mysqld service not available."
    echo "creating ${MYSQL_MAIL_DATABASE} database dump file"
    docker exec -it "${MAIL_CONTAINER_NAME}" mysqldump -u "${MYSQL_ROOT_USER}" -p"${MYSQL_MAIL_ROOT_PASSWORD}" "${MYSQL_MAIL_DATABASE}" > dump.sql ||
        die "${MAIL_CONTAINER_NAME} could not create ${MYSQL_MAIL_DATABASE} database dump file"
    mysql_client -e "CREATE DATABASE \`${MYSQL_MAIL_DATABASE}\`" ||
        die "${MYSQL_CONTAINER_NAME} could not create ${MYSQL_MAIL_DATABASE} database"
    echo "restoring ${MYSQL_MAIL_DATABASE} database dump file"
    mysql_client "${MYSQL_MAIL_DATABASE}" < dump.sql ||
        die "${MYSQL_CONTAINER_NAME} could not restore ${MYSQL_MAIL_DATABASE} database dump file"
    rm -f dump.sql
}

run_mail_server() {
    local MYSQL_SERVER MAIL_PORT HOST_IP ARGS=(--init --privileged)
    MYSQL_SERVER=$(get_mysql_host)

    for MAIL_PORT in "${MAIL_PORTS[@]}"; do
        ARGS+=(-p "${MAIL_PORT}:${MAIL_PORT}")
    done
    if [ "${USE_AS_EXTERNAL_SERVER}" = "true" ]; then
        ARGS+=(-p 8081:8081)
        [ "${MYSQL_SERVER}" = "${MYSQL_CONTAINER_NAME}" ] || ARGS+=(-p 3306:3306)
        for HOST_IP in $(hostname -i | grep -oE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b'); do
            ARGS+=(--add-host="${MAIL_DOMAIN_NAME}:${HOST_IP}")
        done
    fi
    # Without a database server the container uses its own one
    if [ -n "${MYSQL_SERVER}" ]; then
        ARGS+=(-e "MYSQL_SERVER=${MYSQL_SERVER}"
               -e "MYSQL_SERVER_PORT=${MYSQL_PORT}"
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
