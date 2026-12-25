#!/bin/bash

# Common steps of the components: their images and the start of their containers

# Prints the newest release of an image: get_available_version <image name> [the version has to be below this one]
get_available_version() {
    local CREDENTIALS=""
    # The credentials stay out of the xtrace output; the command substitution of the caller ends this
    set +x
    # pull_image takes an image without the registry prefix from Docker Hub, so its version is looked up there too
    if [ -n "${HUB}" ] && [[ "$1" == "${HUB}"/* ]]; then
        if [ -f "${HOME}/.docker/config.json" ]; then
            CREDENTIALS=$(jq -r --arg registry "${HUB}" '.auths[$registry].auth // empty' "${HOME}/.docker/config.json")
        fi
        if [ -z "${CREDENTIALS}" ] && [ -n "${USERNAME}" ] && [ -n "${PASSWORD}" ]; then
            CREDENTIALS=$(printf '%s:%s' "${USERNAME}" "${PASSWORD}" | base64 | tr -d '\n')
        fi
        list_tags "https://${HUB}/v2/${1#"${HUB}"/}" "${CREDENTIALS:+Authorization: Basic ${CREDENTIALS}}"
    else
        # The credentials belong to the given registry, Docker Hub must not get them
        [ -z "${HUB}" ] || local USERNAME="" PASSWORD=""
        list_tags "https://registry-1.docker.io/v2/$1" "$(docker_hub_authorization "$1")"
    fi | grep -E '^[0-9]+([.][0-9]+){1,3}$' | grep -v '^99[.]' | sort_versions_below "${2:-}" | tail -n 1
}

# Sorts the versions from stdin and leaves only those lower than the given one, or all of them without one
sort_versions_below() {
    { cat; [ -z "$1" ] || echo "$1"; } | sort -V | sed "/^${1//./\\.}\$/,\$d"
}

# Loads the image that <prefix>_IMAGE_NAME names from an archive or pulls it, the newest version when <prefix>_VERSION is empty: pull_component <prefix> <argument 2 and the next ones of load_image_archive>...
pull_component() {
    local IMAGE_VARIABLE="$1_IMAGE_NAME" VERSION_VARIABLE="$1_VERSION"
    if [ -f "${!IMAGE_VARIABLE}" ]; then
        load_component_image "$@"
    else
        resolve_version "${VERSION_VARIABLE}" "${!IMAGE_VARIABLE}"
        pull_image "${!IMAGE_VARIABLE}" "${!VERSION_VARIABLE}"
    fi
}

# Succeeds when an update brings another image of a component: component_is_outdated <prefix>
component_is_outdated() {
    local CONTAINER_VARIABLE="$1_CONTAINER_NAME" IMAGE_VARIABLE="$1_IMAGE_NAME" VERSION_VARIABLE="$1_VERSION"
    [ "${UPDATE}" = "true" ] && needs_replacement "${!CONTAINER_VARIABLE}" "${!IMAGE_VARIABLE}" "${!VERSION_VARIABLE}"
}

# Lets update_docker stop the containers with open documents and databases, Docker itself gives them only a few seconds. Docs are the first: they save the documents to the portal
stop_for_docker_update() {
    stop_prepared_container "${DOCUMENT_CONTAINER_NAME}" save_open_documents
    stop_prepared_container "${COMMUNITY_CONTAINER_NAME}" stop_community_server_services
    stop_prepared_container "${MAIL_CONTAINER_NAME}" stop_mail_server_database
    stop_prepared_container "${MYSQL_CONTAINER_NAME}"
}

# The installation goes on after a failed start, so the other components are still connected to each other, and fails at the end
report_failed_start() {
    echo "Failed to start $1" >&2
    START_FAILED="true"
}

# Starts an installed container that needs no replacement: start_installed_container <component> <container ID>
start_installed_container() {
    if [ "${UPDATE}" = "true" ]; then
        echo "The latest version of $1 is already installed."
    else
        echo "$1 is already installed."
    fi
    docker start "$2" || report_failed_start "$1"
}

# Creates and starts the container of a component: start_new_container <component> <container> <docker run argument>...
start_new_container() {
    local COMPONENT="$1" CONTAINER="$2"
    shift 2
    run_container --name "${CONTAINER}" "$@" || report_failed_start "${COMPONENT}"
    [ -n "$(get_container_id "${CONTAINER}")" ] || die "${COMPONENT} not installed."
}
