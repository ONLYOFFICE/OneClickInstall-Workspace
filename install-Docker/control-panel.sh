#!/bin/bash

# The container of ONLYOFFICE Control Panel

pull_control_panel() {
    pull_component CONTROLPANEL controlpanel "${CONTROLPANEL_VERSION}"
}

check_control_panel() {
    [ -n "$(get_container_id "${CONTROLPANEL_CONTAINER_NAME}")" ] || RESTART_COMMUNITY_SERVER="true"
    ! component_is_outdated CONTROLPANEL || check_data_folder "${CONTROLPANEL_CONTAINER_NAME}" "${BASE_DIR}/ControlPanel/data:/var/www/${PRODUCT}/Data"
}

install_control_panel() {
    local CONTROL_PANEL_ID
    CONTROL_PANEL_ID=$(get_container_id "${CONTROLPANEL_CONTAINER_NAME}")
    if [ -n "${CONTROL_PANEL_ID}" ]; then
        if ! component_is_outdated CONTROLPANEL; then
            start_installed_container "ONLYOFFICE CONTROL PANEL" "${CONTROL_PANEL_ID}"
            return
        fi
        warn_about_lost_data "${CONTROLPANEL_CONTAINER_NAME}" /var/lib/mysql
        remove_container "${CONTROLPANEL_CONTAINER_NAME}"
    fi
    run_control_panel
}

run_control_panel() {
    local ARGS=()
    [ -z "${MAIL_SERVER_API_HOST}" ] || ARGS+=(-e "MAIL_SERVER_EXTERNAL=true")
    [ -z "${DOCUMENT_SERVER_HOST}" ] || ARGS+=(-e "DOCUMENT_SERVER_EXTERNAL=true")
    [ -z "${CORE_MACHINEKEY}" ] || ARGS+=(-e "${MACHINEKEY_PARAM}=${CORE_MACHINEKEY}")
    ARGS+=(-v "/var/run/docker.sock:/var/run/docker.sock"
           -v "${BASE_DIR}/CommunityServer/data:/app/${PRODUCT}/CommunityServer/data"
           -v "${BASE_DIR}/ControlPanel/data:/var/www/${PRODUCT}/Data"
           -v "${BASE_DIR}/ControlPanel/logs:/var/log/${PRODUCT}")
    start_new_container "ONLYOFFICE CONTROL PANEL" "${CONTROLPANEL_CONTAINER_NAME}" "${ARGS[@]}" "${CONTROLPANEL_IMAGE_NAME}:${CONTROLPANEL_VERSION}"
}
