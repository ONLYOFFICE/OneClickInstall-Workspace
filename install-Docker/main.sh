#!/bin/bash

# The Docker installation of ONLYOFFICE Workspace. install.sh loads this file and calls main with its arguments; images of cloud marketplaces keep an install.sh of an earlier release, so it must go on working with the current parts

main() {
    local PART
    for PART in common/lib.sh common/swap.sh common/docker.sh common/containers.sh \
        install-Docker/args.sh install-Docker/settings.sh install-Docker/components.sh install-Docker/mysql.sh install-Docker/elasticsearch.sh \
        install-Docker/document-server.sh install-Docker/mail-server.sh install-Docker/control-panel.sh install-Docker/community-server.sh; do
        load_part "${PART}"
    done

    parse_arguments "$@"
    [ -z "${XTRACE_STATE}" ] || set -x
    validate_arguments
    start_installation
}

# Exits when a port of the components to install is taken
check_ports() {
    local PORT="${COMMUNITY_PORT:-80}" RESERVED_PORT PORTS=()
    [[ "${PORT}" =~ ^[0-9]+$ ]] || die "Invalid community port ${PORT}"
    for RESERVED_PORT in "${HTTPS_PORT}" "${XMPP_PORT}" 25 143 587 4190 8081 3306; do
        [ "${PORT}" -ne "${RESERVED_PORT}" ] || die "Community port ${PORT} is reserved. Select another port"
    done

    if [ "${INSTALL_COMMUNITY_SERVER}" = "true" ]; then
        PORTS+=("${PORT}" "${HTTPS_PORT}" "${XMPP_PORT}")
    elif [ "${INSTALL_DOCUMENT_SERVER}" = "true" ] && [ "${USE_AS_EXTERNAL_SERVER}" = "true" ]; then
        PORTS+=(80 "${HTTPS_PORT}")
    fi
    if [ "${INSTALL_MAIL_SERVER}" = "true" ]; then
        PORTS+=("${MAIL_PORTS[@]}")
        [ "${USE_AS_EXTERNAL_SERVER}" != "true" ] || PORTS+=(8081)
        ! mysql_is_published || PORTS+=(3306)
    fi
    [ "${PUBLISH_ELASTICSEARCH}" != "true" ] || PORTS+=(9200)
    [ "${#PORTS[@]}" -eq 0 ] || check_free_ports "${PORTS[@]}"
}

make_directories() {
    mkdir -p "${BASE_DIR}/setup" \
        "${BASE_DIR}"/DocumentServer/{data,logs,fonts,forgotten} \
        "${BASE_DIR}"/MailServer/{data/certs,logs} \
        "${BASE_DIR}"/CommunityServer/{data/certs/tmp,logs} \
        "${BASE_DIR}"/ControlPanel/{data,logs} \
        "${BASE_DIR}"/mysql/{conf.d,data,initdb,logs,.private} || die "Failed to create directories in ${BASE_DIR}"
}

# Exits when a given host does not answer, a host without nc skips the check: check_host_port <host> <port>
check_host_port() {
    ! is_command_exists nc || nc -z -v -w5 "$1" "$2" >/dev/null 2>&1 || die "$1:$2 does not answer"
}

# Runs one step of a component with its function <step>_<name>, the mode "pull" only downloads the image: run_step <pull|check|install> <true|pull|false> <name>
run_step() {
    [ "$2" = "true" ] || [ "$2" = "$1" ] || return 0
    "$1_$3"
}

set_up_components() {
    local STEP MYSQL_MODE="false"
    if [ -n "${MYSQL_HOST}" ]; then
        check_host_port "${MYSQL_HOST}" "${MYSQL_PORT}"
    elif [ "${INSTALL_MAIL_SERVER}" = "true" ] || [ "${INSTALL_COMMUNITY_SERVER}" = "true" ]; then
        MYSQL_MODE="true"
    elif [ "${INSTALL_MAIL_SERVER}" = "pull" ] || [ "${INSTALL_COMMUNITY_SERVER}" = "pull" ]; then
        MYSQL_MODE="pull"
    fi
    if [ -n "${ELASTICSEARCH_HOST}" ]; then
        check_host_port "${ELASTICSEARCH_HOST}" "${ELASTICSEARCH_PORT}"
        INSTALL_ELASTICSEARCH="false"
    fi

    # The downloads and the checks come first, so a failed one leaves the installed containers as they were
    for STEP in pull check install; do
        # The order matters: a container gets the addresses of those that are started before it
        run_step "${STEP}" "${MYSQL_MODE}" mysql_server
        run_step "${STEP}" "${INSTALL_ELASTICSEARCH}" elasticsearch
        run_step "${STEP}" "${INSTALL_DOCUMENT_SERVER}" document_server
        run_step "${STEP}" "${INSTALL_MAIL_SERVER}" mail_server
        run_step "${STEP}" "${INSTALL_CONTROLPANEL}" control_panel
        run_step "${STEP}" "${INSTALL_COMMUNITY_SERVER}" community_server
    done
}

start_installation() {
    local KEEP_DOCS_EXTERNAL="true" INSTALLED_DOCS_HOST
    ! is_macos || die "Not supported OS"
    root_checking

    # Suppress interactive apt/needrestart prompts during automated installs (Debian/Ubuntu only; no effect on RedHat/Amazon Linux)
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

    get_os_info x86_64
    check_hardware 40960 8000 4
    if [ "${UPDATE}" != "true" ]; then
        check_ports
        [ "${INSTALL_MAIL_SERVER}" != "true" ] || prepare_mail_server
    fi
    [ "${MAKESWAP}" != "true" ] || make_swap_on_low_memory "${SWAPFILE}"
    prepare_docker

    docker_login "${HUB}"
    make_directories
    set_partner_data
    create_network "${NETWORK}"

    # An update does not add Mail Server to a portal without it
    [ "${UPDATE}" != "true" ] || [ -n "$(get_container_id "${MAIL_CONTAINER_NAME}")" ] || INSTALL_MAIL_SERVER="false"
    # Only an installation with a new --documentserverip adds Docs of this host to a portal with an external address of Docs
    INSTALLED_DOCS_HOST=$(get_external_docs_host)
    [ "${UPDATE}" = "true" ] || [ "${DOCUMENT_SERVER_HOST:-${INSTALLED_DOCS_HOST}}" = "${INSTALLED_DOCS_HOST}" ] || KEEP_DOCS_EXTERNAL="false"
    read_settings
    keep_community_server_version
    if [ "${KEEP_DOCS_EXTERNAL}" = "true" ] && [ "${INSTALL_DOCUMENT_SERVER}" = "true" ] && [ -n "${DOCUMENT_SERVER_HOST}" ] && [ -z "$(get_container_id "${DOCUMENT_CONTAINER_NAME}")" ]; then
        INSTALL_DOCUMENT_SERVER="false"
        echo "The portal uses ONLYOFFICE Docs at ${DOCUMENT_SERVER_HOST}, no Docs are installed on this host. To move it to Docs here, add --documentserverip ${DOCUMENT_CONTAINER_NAME}"
    fi
    set_up_components

    warn_about_open_servers
    print_jwt_message
    print_mysql_message
    [ "${START_FAILED}" != "true" ] || die "some ONLYOFFICE components failed to start, see the messages above"
    echo ""
    echo "Thank you for installing ONLYOFFICE."
    echo "You can now configure your portal and add Mail Server to your installation (in case you skipped it earlier) using the Control Panel"
    echo "In case you have any questions contact us via http://support.onlyoffice.com or visit our forum at http://community.onlyoffice.com"
    echo ""
}
