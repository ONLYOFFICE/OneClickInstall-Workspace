#!/bin/bash

# The settings that the components share: an installed portal keeps its own ones

read_settings() {
    read_database_settings
    [ "${UPDATE}" != "true" ] || [ -n "${USE_AS_EXTERNAL_SERVER}" ] || restore_published_ports
    set_external_hosts
    MYSQL_PORT="${MYSQL_PORT:-3306}"
    MYSQL_ROOT_USER="${MYSQL_ROOT_USER:-root}"
    MYSQL_DATABASE="${MYSQL_DATABASE:-${PRODUCT}}"
    MYSQL_USER="${MYSQL_USER:-${PRODUCT}_user}"
    ELASTICSEARCH_PORT="${ELASTICSEARCH_PORT:-9200}"
    set_jwt_parameters
    set_core_machinekey
    set_mail_database
    set_mysql_passwords
}

# Takes the JWT settings that have no value yet from a container: inherit_jwt_settings <container> [prefix of the variable names]
inherit_jwt_settings() {
    local SETTING
    for SETTING in JWT_ENABLED JWT_HEADER JWT_SECRET; do
        inherit_setting "${SETTING}" "$1" "${2:-}${SETTING}"
    done
}

# The command line wins, then come the settings of the installed containers, then the defaults
set_jwt_parameters() {
    # Community Server knows the secret of the Docs at an address, a local container left from before can have another one and keeps it when it is updated alone
    [ -z "${DOCUMENT_SERVER_HOST}" ] || [ "${INSTALL_COMMUNITY_SERVER}" != "true" ] || inherit_jwt_settings "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_
    inherit_jwt_settings "${DOCUMENT_CONTAINER_NAME}"
    inherit_jwt_settings "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_
    JWT_ENABLED="${JWT_ENABLED:-true}"
    JWT_HEADER="${JWT_HEADER:-AuthorizationJwt}"

    pause_xtrace
    if [ -z "${JWT_SECRET}" ]; then
        JWT_SECRET=$(random_string 32)
        if [ "${JWT_ENABLED}" = "true" ]; then
            JWT_MESSAGE="JWT is enabled by default. A random secret is generated automatically."
            [ -z "${DOCUMENT_SERVER_HOST}" ] || warn "Community Server gets a random JWT secret that ONLYOFFICE Docs at ${DOCUMENT_SERVER_HOST} does not know: pass the secret of those Docs with --jwtsecret, or --jwtenabled false when JWT is off there"
        fi
    fi
    resume_xtrace
}

# Adds the JWT settings to ARGS of the calling function: add_jwt_settings [prefix of the variable names]
add_jwt_settings() {
    local PREFIX="${1:-}"
    ARGS+=(-e "${PREFIX}JWT_ENABLED=${JWT_ENABLED}" -e "${PREFIX}JWT_HEADER=${JWT_HEADER}" -e "${PREFIX}JWT_SECRET=${JWT_SECRET}")
}

print_jwt_message() {
    local DOCUMENT_SERVER_ID
    DOCUMENT_SERVER_ID=$(get_container_id "${DOCUMENT_CONTAINER_NAME}")
    [ -n "${JWT_MESSAGE:-}" ] && [ -n "${DOCUMENT_SERVER_ID}" ] || return 0
    printf '\n%s Run the command "docker exec %s sudo documentserver-jwt-status.sh" to get information about JWT.\n' "${JWT_MESSAGE}" "${DOCUMENT_SERVER_ID::12}"
    [ -z "${PUBLISHED_DOCS_PORT}" ] || echo "Pass this secret with --jwtsecret to the installation of Community Server that uses these Docs."
}

# An update keeps the ports that earlier releases opened without a word about the danger
warn_about_open_servers() {
    warn_about_open_port "${ELASTICSEARCH_CONTAINER_NAME}" 9200 "Elasticsearch has no password"
    if [ "${MYSQL_ROOT_PASSWORD}" = "${MYSQL_ROOT_DEFAULT_PASSWORD}" ] || [ "${MYSQL_PASSWORD}" = "${MYSQL_DEFAULT_PASSWORD}" ] || [ "${MYSQL_MAIL_ROOT_PASSWORD}" = "${MYSQL_MAIL_DEFAULT_PASSWORD}" ]; then
        warn_about_open_port "${MYSQL_CONTAINER_NAME}" 3306 "MySQL has users with default passwords"
    fi
    [ "${JWT_ENABLED}" = "true" ] || warn_about_open_port "${DOCUMENT_CONTAINER_NAME}" 80 "ONLYOFFICE Docs has JWT turned off"
}

# warn_about_open_port <container> <port> <what makes it dangerous>
warn_about_open_port() {
    local PUBLISHED_PORT
    while IFS= read -r PUBLISHED_PORT; do
        case "${PUBLISHED_PORT}" in
            127.* | "[::1]":* ) ;;
            * ) warn "$3 and is open to other hosts on port ${PUBLISHED_PORT}. Let only the hosts that need it reach it: Docker opens the port past ufw and firewalld" ;;
        esac
    done < <(get_published_ports "$1" "$2")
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

# Takes the settings of the databases from the installed containers. On an update they win over the command line, an installation that adds a component to a stopped portal takes only those that are not given
read_database_settings() {
    local TAKE="inherit_setting" INSTALLED_HOST
    [ "${UPDATE}" != "true" ] || TAKE="restore_setting"

    INSTALLED_HOST=$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_HOST)
    INSTALLED_HOST="${INSTALLED_HOST:-$(get_container_env "${MAIL_CONTAINER_NAME}" MYSQL_SERVER)}"
    # The settings and passwords of one database must not reach another host
    if [ "${UPDATE}" = "true" ] || [ "${MYSQL_HOST:-${INSTALLED_HOST}}" = "${INSTALLED_HOST}" ]; then
        "${TAKE}" MYSQL_HOST "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_HOST
        "${TAKE}" MYSQL_PORT "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_PORT
        "${TAKE}" MYSQL_ROOT_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_ROOT_PASSWORD
        "${TAKE}" MYSQL_DATABASE "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_DB_NAME
        "${TAKE}" MYSQL_USER "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_USER
        "${TAKE}" MYSQL_PASSWORD "${COMMUNITY_CONTAINER_NAME}" MYSQL_SERVER_PASS

        "${TAKE}" MYSQL_HOST "${MAIL_CONTAINER_NAME}" MYSQL_SERVER
        "${TAKE}" MYSQL_PORT "${MAIL_CONTAINER_NAME}" MYSQL_SERVER_PORT
        "${TAKE}" MYSQL_ROOT_USER "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_USER
        "${TAKE}" MYSQL_ROOT_PASSWORD "${MAIL_CONTAINER_NAME}" MYSQL_ROOT_PASSWD
        "${TAKE}" MYSQL_MAIL_DATABASE "${MAIL_CONTAINER_NAME}" MYSQL_SERVER_DB_NAME
    fi

    INSTALLED_HOST=$(get_container_env "${COMMUNITY_CONTAINER_NAME}" ELASTICSEARCH_SERVER_HOST)
    if [ "${UPDATE}" = "true" ] || [ "${ELASTICSEARCH_HOST:-${INSTALLED_HOST}}" = "${INSTALLED_HOST}" ]; then
        "${TAKE}" ELASTICSEARCH_HOST "${COMMUNITY_CONTAINER_NAME}" ELASTICSEARCH_SERVER_HOST
        "${TAKE}" ELASTICSEARCH_PORT "${COMMUNITY_CONTAINER_NAME}" ELASTICSEARCH_SERVER_HTTPPORT
    fi
    # No parameter sets it
    restore_setting MAIL_IMAPSYNC_START_DATE "${COMMUNITY_CONTAINER_NAME}" MAIL_IMAPSYNC_START_DATE
}

# An update keeps the ports that the containers have open
restore_published_ports() {
    PUBLISHED_DOCS_PORT=$(get_published_port "${DOCUMENT_CONTAINER_NAME}" 80)
    PUBLISHED_DOCS_HTTPS_PORT=$(get_published_port "${DOCUMENT_CONTAINER_NAME}" 443)
    PUBLISHED_MAIL_API_PORT=$(get_published_port "${MAIL_CONTAINER_NAME}" 8081)
}

# Prints the address of the external Docs that the portal uses. A container on this host that Community Server does not know comes from Control Panel, which has replaced the external Docs with it
get_external_docs_host() {
    if [ -z "$(get_container_id "${DOCUMENT_CONTAINER_NAME}")" ] || [ -n "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_PORT_80_TCP_ADDR)" ]; then
        get_container_env "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_HOST | grep -vxF -- "${DOCUMENT_CONTAINER_NAME}" || true
    fi
}

# The command line can move the portal to other Docs or another Mail Server and give it their new settings. The containers of this installer are not external
set_external_hosts() {
    [ "${MYSQL_HOST}" != "${MYSQL_CONTAINER_NAME}" ] || MYSQL_HOST=""
    [ "${ELASTICSEARCH_HOST}" != "${ELASTICSEARCH_CONTAINER_NAME}" ] || ELASTICSEARCH_HOST=""
    pause_xtrace
    # A Mail Server on this host goes before any address
    [ "${INSTALL_MAIL_SERVER}" = "true" ] || [ -n "$(get_container_id "${MAIL_CONTAINER_NAME}")" ] || set_external_mail_server
    [ "${MAIL_SERVER_API_HOST}" != "${MAIL_CONTAINER_NAME}" ] || MAIL_SERVER_API_HOST=""
    set_external_docs
    resume_xtrace
}

# Only a new container gets a setting that differs from the installed one: check_external_setting <variable> [variable of Community Server]
check_external_setting() {
    [ -z "${!1}" ] || [ "${!1}" = "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" "${2:-$1}")" ] || RESTART_COMMUNITY_SERVER="true"
}

# Community Server and the Docs of this host get new JWT settings together or both keep the installed ones: check_jwt_settings <installed address of Docs> <address from the command line>
check_jwt_settings() {
    local SETTING LOCAL_DOCS STEPS="${UPDATE}:${INSTALL_DOCUMENT_SERVER}:${INSTALL_COMMUNITY_SERVER}"
    [ -n "$(get_container_id "${COMMUNITY_CONTAINER_NAME}")" ] || STEPS="${UPDATE}:${INSTALL_DOCUMENT_SERVER}:true"
    LOCAL_DOCS=$(get_container_id "${DOCUMENT_CONTAINER_NAME}")
    # The portal leaves the Docs of this host for another address
    [ -z "${DOCUMENT_SERVER_HOST}" ] || [ "${DOCUMENT_SERVER_HOST}" = "$1" ] || LOCAL_DOCS=""
    for SETTING in JWT_ENABLED JWT_HEADER JWT_SECRET; do
        [ -z "${LOCAL_DOCS}" ] || [ -z "${!SETTING}" ] || [ "${!SETTING}" = "$(get_container_env "${DOCUMENT_CONTAINER_NAME}" "${SETTING}")" ] || REPLACE_DOCUMENT_SERVER="true"
    done
    if [ "${REPLACE_DOCUMENT_SERVER}" = "true" ] && [ "${STEPS}" != "true:true:true" ]; then
        if portal_uses_other_docs "$2"; then
            [ "${UPDATE}:${INSTALL_DOCUMENT_SERVER}" = "true:true" ] || REPLACE_DOCUMENT_SERVER="false"
            warn "The portal and ONLYOFFICE Docs on this host can have different JWT settings, only the updated containers get the given ones. If ONLYOFFICE Docs at ${DOCUMENT_SERVER_HOST} are the container of this host, update both with the same settings"
        else
            REPLACE_DOCUMENT_SERVER="false"
            keep_jwt_settings
        fi
    fi
    for SETTING in JWT_ENABLED JWT_HEADER JWT_SECRET; do
        check_external_setting "${SETTING}" "DOCUMENT_SERVER_${SETTING}"
    done
}

# An address can lead to the Docs of this host too, but not when it is given with --installdocs false or when the secrets differ already: portal_uses_other_docs <address from the command line>
portal_uses_other_docs() {
    [ -n "${DOCUMENT_SERVER_HOST}" ] || return 1
    [ "${INSTALL_COMMUNITY_SERVER}:${INSTALL_DOCUMENT_SERVER}:$1" = "true:false:${DOCUMENT_SERVER_HOST}" ] ||
        [ "$(get_container_env "${DOCUMENT_CONTAINER_NAME}" JWT_SECRET)" != "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_JWT_SECRET)" ]
}

keep_jwt_settings() {
    JWT_ENABLED="" JWT_HEADER="" JWT_SECRET=""
    if [ -z "$(get_container_id "${COMMUNITY_CONTAINER_NAME}")" ]; then
        warn "ONLYOFFICE Docs on this host keep their JWT settings: only an update of these Docs can change them"
        return
    fi
    warn "The given JWT settings are not applied: the portal works with those of ONLYOFFICE Docs on this host, only an update of both can change them"
    [ -z "${DOCUMENT_SERVER_HOST}" ] || warn "If ONLYOFFICE Docs at ${DOCUMENT_SERVER_HOST} run on another host, update Community Server with --documentserverip ${DOCUMENT_SERVER_HOST} --installdocs false"
}

set_external_mail_server() {
    local INSTALLED_HOST
    INSTALLED_HOST=$(get_container_env "${COMMUNITY_CONTAINER_NAME}" MAIL_SERVER_API_HOST)
    MAIL_SERVER_API_HOST="${MAIL_SERVER_API_HOST:-${INSTALLED_HOST}}"
    [ "${MAIL_SERVER_API_HOST}" != "${INSTALLED_HOST}" ] || inherit_setting MAIL_DOMAIN_NAME "${COMMUNITY_CONTAINER_NAME}" MAIL_DOMAIN_NAME
    check_external_setting MAIL_SERVER_API_HOST
    [ -n "${MAIL_SERVER_API_HOST}" ] && [ "${MAIL_SERVER_API_HOST}" != "${MAIL_CONTAINER_NAME}" ] || return 0
    check_external_setting MAIL_DOMAIN_NAME
    check_external_setting MAIL_SERVER_DB_HOST
    check_external_setting MYSQL_MAIL_DATABASE MAIL_SERVER_DB_NAME
    check_external_setting MYSQL_MAIL_USER MAIL_SERVER_DB_USER
    check_external_setting MYSQL_MAIL_ROOT_PASSWORD MAIL_SERVER_DB_PASS
}

set_external_docs() {
    local INSTALLED_HOST GIVEN_HOST="${DOCUMENT_SERVER_HOST}"
    INSTALLED_HOST=$(get_external_docs_host)
    DOCUMENT_SERVER_HOST="${DOCUMENT_SERVER_HOST:-${INSTALLED_HOST}}"
    [ "${DOCUMENT_SERVER_HOST}" != "${DOCUMENT_CONTAINER_NAME}" ] || DOCUMENT_SERVER_HOST=""
    [ "${DOCUMENT_SERVER_HOST}" = "${INSTALLED_HOST}" ] || RESTART_COMMUNITY_SERVER="true"
    check_jwt_settings "${INSTALLED_HOST}" "${GIVEN_HOST}"
    [ -z "${DOCUMENT_SERVER_HOST}" ] || [ "${DOCUMENT_SERVER_HOST}" = "${INSTALLED_HOST}" ] || [ -n "${JWT_SECRET}" ] || [ -z "$(get_container_env "${COMMUNITY_CONTAINER_NAME}" DOCUMENT_SERVER_JWT_SECRET)" ] ||
        warn "Community Server keeps its JWT secret: pass the one of ONLYOFFICE Docs at ${DOCUMENT_SERVER_HOST} with --jwtsecret when those have another one"
}
