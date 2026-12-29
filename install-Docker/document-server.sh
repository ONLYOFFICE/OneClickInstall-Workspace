#!/bin/bash

# The container of ONLYOFFICE Docs

pull_document_server() {
    local REQUESTED_VERSION="${DOCUMENT_VERSION}" EDITION_IMAGE="onlyoffice/documentserver"
    [ "${INSTALLATION_TYPE}" != "WORKSPACE_ENTERPRISE" ] || EDITION_IMAGE+="-ee"
    DOCUMENT_IMAGE_NAME="${DOCUMENT_IMAGE_NAME:-${EDITION_IMAGE}}"
    if [ ! -f "${DOCUMENT_IMAGE_NAME}" ]; then
        [ "${INSTALL_DOCUMENT_SERVER}" = "pull" ] || ! keeps_installed_container "${DOCUMENT_CONTAINER_NAME}" || return 0
        [ -n "${DOCUMENT_VERSION}" ] || find_document_version
        pull_image "${DOCUMENT_IMAGE_NAME}" "${DOCUMENT_VERSION}"
        return
    fi

    load_component_image DOCUMENT documentserver "${DOCUMENT_VERSION}" "" "${EDITION_IMAGE##*/}"
    # The version of a tag such as latest is not known, so only a numeric one is checked
    if [ -z "${REQUESTED_VERSION}" ] && [[ "${DOCUMENT_VERSION}" =~ ^[0-9.]+$ ]]; then
        set_document_version_limit
        if [ -n "${DOCUMENT_VERSION_LIMIT}" ] && version_at_least "${DOCUMENT_VERSION}" "${DOCUMENT_VERSION_LIMIT}"; then
            die "This Community Server needs Docs below ${DOCUMENT_VERSION_LIMIT}, but the archive has ${DOCUMENT_IMAGE_NAME}:${DOCUMENT_VERSION}; set a lower version from the archive with -dv, or this one to install it anyway."
        fi
    fi
}

# Sets DOCUMENT_VERSION to the newest version that works with Community Server
find_document_version() {
    set_document_version_limit
    resolve_version DOCUMENT_VERSION "${DOCUMENT_IMAGE_NAME}" "${DOCUMENT_VERSION_LIMIT}"
    # When there are no versions at all, the registry has failed, and pull_image reports that
    if [ -z "${DOCUMENT_VERSION}" ] && [ -n "${DOCUMENT_VERSION_LIMIT}" ] && [ -n "$(get_available_version "${DOCUMENT_IMAGE_NAME}")" ]; then
        die "No ${DOCUMENT_IMAGE_NAME} version below ${DOCUMENT_VERSION_LIMIT} found for this Community Server; set the version with -dv."
    fi
}

# Sets DOCUMENT_VERSION_LIMIT when the release Docs image will run next to a release Community Server that still needs :8000; also pins COMMUNITY_VERSION to the newest tag when it is unset. A private registry holds the same images under its own prefix
set_document_version_limit() {
    local COMMUNITY_IMAGE
    DOCUMENT_VERSION_LIMIT=""
    [[ "${DOCUMENT_IMAGE_NAME}" =~ (^|/)onlyoffice/documentserver(-ee|-de)?$ ]] || return 0

    if [ "${INSTALL_COMMUNITY_SERVER}" = "false" ]; then
        COMMUNITY_IMAGE=$(get_container_image "${COMMUNITY_CONTAINER_NAME}")
    else
        if [ -f "${COMMUNITY_IMAGE_NAME}" ]; then
            # Loaded once here, the later pull_community_server then finds the image locally
            pull_community_server
        elif [[ "${COMMUNITY_IMAGE_NAME}" =~ (^|/)onlyoffice/communityserver$ ]]; then
            # Resolved once here, pull_community_server installs this same version
            resolve_version COMMUNITY_VERSION "${COMMUNITY_IMAGE_NAME}"
        fi
        COMMUNITY_IMAGE="${COMMUNITY_IMAGE_NAME}:${COMMUNITY_VERSION}"
    fi

    [[ "${COMMUNITY_IMAGE}" =~ (^|/)onlyoffice/communityserver:([^:/]+)$ ]] || return 0
    ! version_at_least "${COMMUNITY_VERSION_NEEDS_DOCSERVICE_PORT}" "${BASH_REMATCH[2]}" || DOCUMENT_VERSION_LIMIT="${DOCUMENT_VERSION_BELOW}"
}

# New JWT settings reach the installed container only when an update creates it again
document_server_is_outdated() {
    [ "${REPLACE_DOCUMENT_SERVER}" = "true" ] || component_is_outdated DOCUMENT
}

check_document_server() {
    [ -n "$(get_container_id "${DOCUMENT_CONTAINER_NAME}")" ] || RESTART_COMMUNITY_SERVER="true"
    ! document_server_is_outdated || check_data_folder "${DOCUMENT_CONTAINER_NAME}" "${BASE_DIR}/DocumentServer/data:/var/www/${PRODUCT}/Data"
}

install_document_server() {
    local DOCUMENT_SERVER_ID
    DOCUMENT_SERVER_ID=$(get_container_id "${DOCUMENT_CONTAINER_NAME}")
    # An update of the Community edition starts the trial of the Enterprise one
    if [ "${UPDATE}" = "true" ] && [[ "$(get_container_image "${DOCUMENT_CONTAINER_NAME}")" =~ (^|/)onlyoffice/documentserver(:[^/]*)?$ ]]; then
        ACTIVATE_COMMUNITY_SERVER_TRIAL="true"
    fi
    if [ -n "${DOCUMENT_SERVER_ID}" ]; then
        if ! document_server_is_outdated; then
            start_installed_container "ONLYOFFICE DOCUMENT SERVER" "${DOCUMENT_SERVER_ID}"
            return
        fi
        remove_document_server
    fi
    run_document_server
}

remove_document_server() {
    warn_about_lost_data "${DOCUMENT_CONTAINER_NAME}" "/etc/${PRODUCT}" /etc/letsencrypt "/var/lib/${PRODUCT}" /usr/share/fonts/truetype/custom \
        /var/lib/postgresql /var/lib/rabbitmq /var/lib/redis
    save_open_documents
    remove_container "${DOCUMENT_CONTAINER_NAME}"
}

run_document_server() {
    # On a stop the container saves the open documents first; Docker kills it after 10 s by default
    local DATA_DIR="${BASE_DIR}/DocumentServer" ARGS=(--stop-timeout 60)
    [ -z "${PUBLISHED_DOCS_PORT}" ] || ARGS+=(-p "${PUBLISHED_DOCS_PORT}:80")
    [ -z "${PUBLISHED_DOCS_HTTPS_PORT}" ] || ARGS+=(-p "${PUBLISHED_DOCS_HTTPS_PORT}:443")
    add_jwt_settings
    ARGS+=(-v "${DATA_DIR}/data:/var/www/${PRODUCT}/Data"
           -v "${DATA_DIR}/logs:/var/log/${PRODUCT}"
           -v "${DATA_DIR}/fonts:/usr/share/fonts/truetype/custom"
           -v "${DATA_DIR}/forgotten:/var/lib/${PRODUCT}/documentserver/App_Data/cache/files/forgotten")
    start_new_container "ONLYOFFICE DOCUMENT SERVER" "${DOCUMENT_CONTAINER_NAME}" "${ARGS[@]}" "${DOCUMENT_IMAGE_NAME}:${DOCUMENT_VERSION}"
}
