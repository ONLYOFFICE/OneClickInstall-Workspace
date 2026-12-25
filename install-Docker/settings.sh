#!/bin/bash

# The settings that the components share: an installed portal keeps its own ones

read_settings() {
    set_jwt_parameters
    set_core_machinekey
    [ "${UPDATE}" != "true" ] || restore_settings
}

# The command line wins, then come the settings of the installed containers, then the defaults
set_jwt_parameters() {
    inherit_setting JWT_ENABLED "${DOCUMENT_CONTAINER_NAME}" JWT_ENABLED
    inherit_setting JWT_ENABLED "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_JWT_ENABLED
    inherit_setting JWT_HEADER "${DOCUMENT_CONTAINER_NAME}" JWT_HEADER
    inherit_setting JWT_HEADER "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_JWT_HEADER
    inherit_setting JWT_SECRET "${DOCUMENT_CONTAINER_NAME}" JWT_SECRET
    inherit_setting JWT_SECRET "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_JWT_SECRET
    JWT_ENABLED="${JWT_ENABLED:-true}"
    JWT_HEADER="${JWT_HEADER:-AuthorizationJwt}"

    pause_xtrace
    if [ -z "${JWT_SECRET}" ] && [ "${USE_AS_EXTERNAL_SERVER}" != "true" ]; then
        JWT_SECRET=$(random_string 32)
        [ "${JWT_ENABLED}" != "true" ] || JWT_MESSAGE="JWT is enabled by default. A random secret is generated automatically."
    fi
    resume_xtrace
}

# Adds the JWT settings to ARGS of the calling function; without a secret JWT is off: add_jwt_settings [prefix of the variable names]
add_jwt_settings() {
    local PREFIX="${1:-}"
    if [ -n "${JWT_SECRET}" ]; then
        ARGS+=(-e "${PREFIX}JWT_ENABLED=${JWT_ENABLED}" -e "${PREFIX}JWT_HEADER=${JWT_HEADER}" -e "${PREFIX}JWT_SECRET=${JWT_SECRET}")
    else
        ARGS+=(-e "${PREFIX}JWT_ENABLED=false")
    fi
}

print_jwt_message() {
    local DOCUMENT_SERVER_ID
    DOCUMENT_SERVER_ID=$(get_container_id "${DOCUMENT_CONTAINER_NAME}")
    [ -n "${JWT_MESSAGE:-}" ] && [ -n "${DOCUMENT_SERVER_ID}" ] || return 0
    printf '\n%s Run the command "docker exec %s sudo documentserver-jwt-status.sh" to get information about JWT.\n' "${JWT_MESSAGE}" "${DOCUMENT_SERVER_ID::12}"
}

# Community Server and Control Panel need the same key; only a new portal gets a generated one
set_core_machinekey() {
    local MACHINEKEY_FILE="${BASE_DIR}/CommunityServer/data/.private/machinekey"
    pause_xtrace
    if [ -z "${CORE_MACHINEKEY}" ] && [ -f "${MACHINEKEY_FILE}" ]; then
        CORE_MACHINEKEY=$(cat "${MACHINEKEY_FILE}")
    fi
    inherit_setting CORE_MACHINEKEY "${CONTROLPANEL_CONTAINER_NAME}" "${MACHINEKEY_PARAM}"
    inherit_setting CORE_MACHINEKEY "${COMMUNITY_CONTAINER_NAME}" "${MACHINEKEY_PARAM}"
    if [ -z "${CORE_MACHINEKEY}" ] && [ "${UPDATE}" != "true" ] && [ "${USE_AS_EXTERNAL_SERVER}" != "true" ]; then
        CORE_MACHINEKEY=$(random_string 12)
    fi
    resume_xtrace
}

# An update takes the settings of the databases from the installed containers, they win over the command line
restore_settings() {
    restore_setting MYSQL_HOST "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_HOST
    restore_setting MYSQL_ROOT_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_ROOT_PASSWORD
    restore_setting MYSQL_DATABASE "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_DB_NAME
    restore_setting MYSQL_USER "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_USER
    restore_setting MYSQL_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_PASS
    restore_setting ELASTICSEARCH_HOST "${COMMUNITY_CONTAINER_NAME}" ELASTICSEARCH_SERVER_HOST
    restore_setting ELASTICSEARCH_PORT "${COMMUNITY_CONTAINER_NAME}" ELASTICSEARCH_SERVER_HTTPPORT
    restore_setting MAIL_IMAPSYNC_START_DATE "${COMMUNITY_CONTAINER_NAME}" MAIL_IMAPSYNC_START_DATE

    restore_setting MYSQL_HOST "${MAIL_CONTAINER_NAME}" MYSQL_SERVER
    restore_setting MYSQL_PORT "${MAIL_CONTAINER_NAME}" MYSQL_SERVER_PORT
    restore_setting MYSQL_ROOT_USER "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_USER
    restore_setting MYSQL_ROOT_PASSWORD "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_PASSWD
    restore_setting MYSQL_MAIL_DATABASE "${MAIL_CONTAINER_NAME}" MYSQL_SERVER_DB_NAME

    # These hold only external hosts
    [ "${MYSQL_HOST}" != "${MYSQL_CONTAINER_NAME}" ] || MYSQL_HOST=""
    [ "${ELASTICSEARCH_HOST}" != "${ELASTICSEARCH_CONTAINER_NAME}" ] || ELASTICSEARCH_HOST=""
}
