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
    local RESERVED_PORT PORTS=()
    [[ "${COMMUNITY_PORT}" =~ ^[0-9]+$ ]] || die "Invalid community port ${COMMUNITY_PORT}"
    for RESERVED_PORT in "${HTTPS_PORT}" 5222 25 143 587 4190 8081 3306; do
        [ "${COMMUNITY_PORT}" -ne "${RESERVED_PORT}" ] || die "Community port ${COMMUNITY_PORT} is reserved. Select another port"
    done

    if [ "${INSTALL_COMMUNITY_SERVER}" = "true" ]; then
        PORTS+=("${COMMUNITY_PORT}" "${HTTPS_PORT}" 5222)
    elif [ "${INSTALL_DOCUMENT_SERVER}" = "true" ] && [ "${USE_AS_EXTERNAL_SERVER}" = "true" ]; then
        PORTS+=(80 "${HTTPS_PORT}")
    fi
    if [ "${INSTALL_MAIL_SERVER}" = "true" ]; then
        PORTS+=("${MAIL_PORTS[@]}")
        if [ "${USE_AS_EXTERNAL_SERVER}" = "true" ]; then
            PORTS+=(8081)
            [ -n "${MYSQL_HOST}" ] || PORTS+=(3306)
        fi
    fi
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

# Exits before the first change when a container that this run may replace keeps its data outside of the folder that the new one gets
check_data_folders() {
    [ "${INSTALL_COMMUNITY_SERVER}" != "true" ] || check_data_folder "${COMMUNITY_CONTAINER_NAME}" "${BASE_DIR}/CommunityServer/data:/var/www/${PRODUCT}/Data"
    # An installation replaces only Community Server, to connect it to the added components
    [ "${UPDATE}" = "true" ] || return 0
    [ "${INSTALL_DOCUMENT_SERVER}" != "true" ] || check_data_folder "${DOCUMENT_CONTAINER_NAME}" "${BASE_DIR}/DocumentServer/data:/var/www/${PRODUCT}/Data"
    [ "${INSTALL_MAIL_SERVER}" != "true" ] || check_data_folder "${MAIL_CONTAINER_NAME}" "${BASE_DIR}/MailServer/data:/var/vmail"
    [ "${INSTALL_CONTROLPANEL}" != "true" ] || check_data_folder "${CONTROLPANEL_CONTAINER_NAME}" "${BASE_DIR}/ControlPanel/data:/var/www/${PRODUCT}/Data"
}

# Pulls the image of a component with pull_<name>, and with the mode "true" also starts its container with install_<name>: set_up <true|pull|false> <name>
set_up() {
    [ "$1" != "false" ] || return 0
    "pull_$2"
    [ "$1" != "true" ] || "install_$2"
}

# The order matters: a container gets the addresses of those that are started before it
set_up_components() {
    if [ -n "${MYSQL_HOST}" ]; then
        check_host_port "${MYSQL_HOST}" "${MYSQL_PORT}"
    elif [ "${INSTALL_MAIL_SERVER}" = "true" ] || [ "${INSTALL_COMMUNITY_SERVER}" = "true" ]; then
        set_up true mysql_server
    elif [ "${INSTALL_MAIL_SERVER}" = "pull" ] || [ "${INSTALL_COMMUNITY_SERVER}" = "pull" ]; then
        set_up pull mysql_server
    fi

    if [ -n "${ELASTICSEARCH_HOST}" ]; then
        check_host_port "${ELASTICSEARCH_HOST}" "${ELASTICSEARCH_PORT}"
    else
        set_up "${INSTALL_ELASTICSEARCH}" elasticsearch
    fi

    set_up "${INSTALL_DOCUMENT_SERVER}" document_server
    set_up "${INSTALL_MAIL_SERVER}" mail_server
    set_up "${INSTALL_CONTROLPANEL}" control_panel
    set_up "${INSTALL_COMMUNITY_SERVER}" community_server
}

start_installation() {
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

    read_settings
    # An update does not add Mail Server to a portal without it
    [ "${UPDATE}" != "true" ] || [ -n "$(get_container_id "${MAIL_CONTAINER_NAME}")" ] || INSTALL_MAIL_SERVER="false"
    check_data_folders
    set_up_components

    print_jwt_message
    [ "${START_FAILED}" != "true" ] || die "some ONLYOFFICE components failed to start, see the messages above"
    echo ""
    echo "Thank you for installing ONLYOFFICE."
    echo "You can now configure your portal and add Mail Server to your installation (in case you skipped it earlier) using the Control Panel"
    echo "In case you have any questions contact us via http://support.onlyoffice.com or visit our forum at http://community.onlyoffice.com"
    echo ""
}
