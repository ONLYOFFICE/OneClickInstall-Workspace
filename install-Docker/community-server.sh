#!/bin/bash

# The container of ONLYOFFICE Community Server

pull_community_server() {
    pull_component COMMUNITY communityserver "${COMMUNITY_VERSION}"
}

# An installation can create Community Server again for a new component or setting, only --update or --communityversion changes its version
keep_community_server_version() {
    local INSTALLED_IMAGE
    [ "${INSTALL_COMMUNITY_SERVER}" = "true" ] && [ -z "${COMMUNITY_VERSION}" ] && keeps_installed_container "${COMMUNITY_CONTAINER_NAME}" || return 0
    INSTALLED_IMAGE=$(get_container_image "${COMMUNITY_CONTAINER_NAME}")
    # The tag latest and an image without a tag mean the newest release
    [[ "${INSTALLED_IMAGE}" =~ ^(.+):([0-9][0-9.]*)$ ]] && [ "${BASH_REMATCH[1]}" = "${COMMUNITY_IMAGE_NAME}" ] || return 0
    COMMUNITY_VERSION="${BASH_REMATCH[2]}"
}

set_partner_data() {
    [ -n "${PARTNER_DATA_FILE}" ] || return 0
    install_command curl
    curl -fsSL --retry 3 -o "${BASE_DIR}/CommunityServer/data/json-data.txt" "${PARTNER_DATA_FILE}" || warn "failed to download the partner data ${PARTNER_DATA_FILE}"
}

# Runs after the checks of the other components, they find out whether the container is replaced
check_community_server() {
    ! community_server_is_outdated || check_data_folder "${COMMUNITY_CONTAINER_NAME}" "${BASE_DIR}/CommunityServer/data:/var/www/${PRODUCT}/Data"
}

install_community_server() {
    local COMMUNITY_SERVER_ID
    COMMUNITY_SERVER_ID=$(get_container_id "${COMMUNITY_CONTAINER_NAME}")
    if [ -n "${COMMUNITY_SERVER_ID}" ]; then
        if ! community_server_is_outdated; then
            [ "${ACTIVATE_COMMUNITY_SERVER_TRIAL}" != "true" ] || docker restart "${COMMUNITY_CONTAINER_NAME}"
            start_installed_container "ONLYOFFICE COMMUNITY SERVER" "${COMMUNITY_SERVER_ID}"
            return
        fi
        remove_community_server
    fi
    run_community_server
    restore_partner_data
    set_up_community_server_data
}

# A new container has to know an added component and other settings of external Docs or Mail Server; an update also brings another image or moves the database out of the container of the portal or of Mail Server
community_server_is_outdated() {
    [ "${RESTART_COMMUNITY_SERVER}" != "true" ] || return 0
    [ "${UPDATE}" = "true" ] || return 1
    [ "${MOVE_COMMUNITY_SERVER_DATABASE}" = "true" ] || [ "${MOVE_MAIL_SERVER_DATABASE}" = "true" ] || mail_database_address_changed ||
        needs_replacement "${COMMUNITY_CONTAINER_NAME}" "${COMMUNITY_IMAGE_NAME}" "${COMMUNITY_VERSION}"
}

# Succeeds when an earlier update has moved the database of Mail Server, but has not replaced Community Server
mail_database_address_changed() {
    [ -n "$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_SERVER)" ] &&
        [ "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_DB_HOST)" != "$(get_mysql_host)" ]
}

# The default branding is kept in the data folder while the container is replaced; docker cp works with a container that does not run, docker exec does not
save_partner_data() {
    docker cp "${COMMUNITY_CONTAINER_NAME}:/var/www/${PRODUCT}/WebStudio/App_Data/static/partnerdata" "${BASE_DIR}/CommunityServer/data/" ||
        warn "the new container of ONLYOFFICE Community Server does not get the default branding of the old one"
}

# docker cp keeps the owner of the files, so they get the one that the folder has in the new container: Community Server writes there
restore_partner_data() {
    local SAVED_FOLDER="${BASE_DIR}/CommunityServer/data/partnerdata" STATIC_FOLDER="${COMMUNITY_CONTAINER_NAME}:/var/www/${PRODUCT}/WebStudio/App_Data/static" OWNER
    [ -d "${SAVED_FOLDER}" ] || return 0
    OWNER=$(docker cp "${STATIC_FOLDER}/partnerdata" - | tar -t -v --numeric-owner | awk 'NR == 1 {print $2}')
    if [ -n "${OWNER}" ] && chown -R "${OWNER/\//:}" "${SAVED_FOLDER}" && docker cp "${SAVED_FOLDER}" "${STATIC_FOLDER}/"; then
        rm -rf "${SAVED_FOLDER}"
    else
        warn "the default branding of ONLYOFFICE Community Server is not restored. It stays in ${SAVED_FOLDER}, the update that replaces the container next puts it back"
    fi
}

stop_community_server_services() {
    docker exec "${COMMUNITY_CONTAINER_NAME}" service god stop || echo "${COMMUNITY_CONTAINER_NAME} god service could not be stopped correctly."
    docker exec "${COMMUNITY_CONTAINER_NAME}" service mysql stop || echo "${COMMUNITY_CONTAINER_NAME} mysql service could not be stopped correctly."
}

# Removes the installed container, the new one takes over its ports
remove_community_server() {
    local INSTALLED_PORT
    warn_about_lost_data "${COMMUNITY_CONTAINER_NAME}" /var/lib/mysql
    INSTALLED_PORT=$(get_published_port "${COMMUNITY_CONTAINER_NAME}" 80)
    COMMUNITY_HTTPS_PORT=$(get_published_port "${COMMUNITY_CONTAINER_NAME}" 443)
    COMMUNITY_XMPP_PORT=$(get_published_port "${COMMUNITY_CONTAINER_NAME}" 5222)
    # Its closed ports stay closed; one without the HTTP port, such as on the network of the host, gets the default ones
    if [ -z "${INSTALLED_PORT}" ]; then
        COMMUNITY_HTTPS_PORT="${COMMUNITY_HTTPS_PORT:-${HTTPS_PORT}}"
        COMMUNITY_XMPP_PORT="${COMMUNITY_XMPP_PORT:-${XMPP_PORT}}"
    fi
    # --communityport gives another port only to a stopped container, docker port does not answer for one
    [ -z "${COMMUNITY_PORT}" ] || [ -n "$(docker port "${COMMUNITY_CONTAINER_NAME}" 80)" ] || INSTALLED_PORT=""
    COMMUNITY_PORT="${INSTALLED_PORT:-${COMMUNITY_PORT}}"
    save_partner_data
    stop_community_server_services
    remove_container "${COMMUNITY_CONTAINER_NAME}"
}

run_community_server() {
    # systemd in the container stops on SIGRTMIN+3 only and may need 30 s; by default Docker sends SIGTERM and kills it after 10 s
    local ARGS=(--stop-signal=SIGRTMIN+3 --stop-timeout 60)
    ARGS+=(--privileged -p "${COMMUNITY_PORT:-80}:80")
    [ -z "${COMMUNITY_HTTPS_PORT}" ] || ARGS+=(-p "${COMMUNITY_HTTPS_PORT}:443")
    [ -z "${COMMUNITY_XMPP_PORT}" ] || ARGS+=(-p "${COMMUNITY_XMPP_PORT}:5222")
    ARGS+=(--cgroupns host)
    add_database_settings
    add_mail_settings
    add_document_server_settings
    if [ -n "$(get_container_id "${CONTROLPANEL_CONTAINER_NAME}")" ]; then
        ARGS+=(-e "CONTROL_PANEL_PORT_80_TCP=80" -e "CONTROL_PANEL_PORT_80_TCP_ADDR=${CONTROLPANEL_CONTAINER_NAME}")
    fi
    [ -z "${CORE_MACHINEKEY}" ] || ARGS+=(-e "${MACHINEKEY_PARAM}=${CORE_MACHINEKEY}")
    ARGS+=(-v "${BASE_DIR}/CommunityServer/letsencrypt:/etc/letsencrypt"
           -v "/sys/fs/cgroup:/sys/fs/cgroup:rw"
           -v "${BASE_DIR}/CommunityServer/data:/var/www/${PRODUCT}/Data"
           -v "${BASE_DIR}/CommunityServer/logs:/var/log/${PRODUCT}"
           -v "${BASE_DIR}/DocumentServer/data:/var/www/${PRODUCT}/DocumentServerData")
    start_new_container "ONLYOFFICE COMMUNITY SERVER" "${COMMUNITY_CONTAINER_NAME}" "${ARGS[@]}" "${COMMUNITY_IMAGE_NAME}:${COMMUNITY_VERSION}"
}

# The add_*_settings functions add the addresses of the other components to ARGS of run_community_server
add_database_settings() {
    local MYSQL_SERVER ELASTICSEARCH_SERVER
    MYSQL_SERVER=$(get_mysql_host)
    if [ -n "${MYSQL_SERVER}" ]; then
        ARGS+=(-e "MYSQL_SERVER_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD}"
               -e "MYSQL_SERVER_DB_NAME=${MYSQL_DATABASE}"
               -e "MYSQL_SERVER_HOST=${MYSQL_SERVER}"
               -e "MYSQL_SERVER_PORT=$(get_mysql_port)"
               -e "MYSQL_SERVER_USER=${MYSQL_USER}"
               -e "MYSQL_SERVER_PASS=${MYSQL_PASSWORD}")
    fi
    ELASTICSEARCH_SERVER=$(get_elasticsearch_host)
    if [ -n "${ELASTICSEARCH_SERVER}" ]; then
        ARGS+=(-e "ELASTICSEARCH_SERVER_HOST=${ELASTICSEARCH_SERVER}" -e "ELASTICSEARCH_SERVER_HTTPPORT=${ELASTICSEARCH_PORT}")
    fi
}

add_mail_settings() {
    local MYSQL_SERVER
    MYSQL_SERVER=$(get_mysql_host)
    if [ -z "$(get_container_id "${MAIL_CONTAINER_NAME}")" ]; then
        [ -z "${MAIL_SERVER_API_HOST}" ] || add_external_mail_settings
    elif [ -n "${MYSQL_SERVER}" ] && mail_server_has_database; then
        # MySQL 8 of the image cannot log in to this old database: with its address the image overwrites the mail settings of the portal with empty ones, without it they stay
        ARGS+=(-e "MAIL_SERVER_API_HOST=${MAIL_CONTAINER_NAME}")
    elif [ -n "${MYSQL_SERVER}" ]; then
        ARGS+=(-e "MAIL_SERVER_API_HOST=${MAIL_CONTAINER_NAME}"
               -e "MAIL_SERVER_DB_HOST=${MYSQL_SERVER}"
               -e "MAIL_SERVER_DB_NAME=${MYSQL_MAIL_DATABASE}"
               -e "MAIL_SERVER_DB_PORT=$(get_mysql_port)"
               -e "MAIL_SERVER_DB_USER=${MYSQL_ROOT_USER}"
               -e "MAIL_SERVER_DB_PASS=${MYSQL_ROOT_PASSWORD}")
    else
        ARGS+=(-e "MAIL_SERVER_API_HOST=${MAIL_CONTAINER_NAME}" -e "MAIL_SERVER_DB_HOST=${MAIL_CONTAINER_NAME}")
    fi
    [ -n "${MAIL_DOMAIN_NAME}" ] || [ -z "$(get_container_id "${MAIL_CONTAINER_NAME}")" ] || MAIL_DOMAIN_NAME=$(get_mail_domain)
    [ -z "${MAIL_DOMAIN_NAME}" ] || ARGS+=(-e "MAIL_DOMAIN_NAME=${MAIL_DOMAIN_NAME}")
    ARGS+=(-e "MAIL_IMAPSYNC_START_DATE=${MAIL_IMAPSYNC_START_DATE}")
}

# The settings of a Mail Server on another host
add_external_mail_settings() {
    local DATABASE_HOST="${MAIL_SERVER_DB_HOST:-${MAIL_SERVER_API_HOST}}"
    ARGS+=(-e "MAIL_SERVER_API_HOST=${MAIL_SERVER_API_HOST}"
           -e "MAIL_SERVER_DB_HOST=${DATABASE_HOST}"
           -e "MAIL_SERVER_DB_NAME=${MYSQL_MAIL_DATABASE}"
           -e "MAIL_SERVER_DB_USER=${MYSQL_MAIL_USER}"
           -e "MAIL_SERVER_DB_PASS=${MYSQL_MAIL_ROOT_PASSWORD}")
    [ "${MYSQL_MAIL_ROOT_PASSWORD}" != "${MYSQL_MAIL_DEFAULT_PASSWORD}" ] || warn "Community Server connects to the database of Mail Server at ${DATABASE_HOST} with the default password. If the installation there has generated another one, pass it with --mysqlmailpassword"
}

add_document_server_settings() {
    [ -z "${DOCUMENT_SERVER_HOST}" ] || ARGS+=(-e "DOCUMENT_SERVER_HOST=${DOCUMENT_SERVER_HOST}")
    [ -z "$(get_container_id "${DOCUMENT_CONTAINER_NAME}")" ] || ARGS+=(-e "DOCUMENT_SERVER_PORT_80_TCP_ADDR=${DOCUMENT_CONTAINER_NAME}")
    add_jwt_settings DOCUMENT_SERVER_
}

# Lets Community Server and Docs write to the shared folder
set_up_community_server_data() {
    local COMMUNITY_SERVER_ID DOCUMENT_SERVER_ID DOCUMENT_SERVER_UID
    COMMUNITY_SERVER_ID=$(get_container_id "${COMMUNITY_CONTAINER_NAME}")
    DOCUMENT_SERVER_ID=$(get_container_id "${DOCUMENT_CONTAINER_NAME}")
    [ -n "${DOCUMENT_SERVER_ID}" ] || return 0
    DOCUMENT_SERVER_UID=$(docker exec "${DOCUMENT_SERVER_ID}" id -u ds)
    docker exec "${COMMUNITY_SERVER_ID}" chown -R "${DOCUMENT_SERVER_UID}:${PRODUCT}" "/var/www/${PRODUCT}/DocumentServerData"
    docker exec "${COMMUNITY_SERVER_ID}" chmod -R g+w "/var/www/${PRODUCT}/DocumentServerData"
}
