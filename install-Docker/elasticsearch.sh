#!/bin/bash

# The search container: Elasticsearch

pull_elasticsearch() {
    pull_component ELASTICSEARCH elasticsearch "" "${ELASTICSEARCH_VERSION}"
}

check_elasticsearch() {
    [ -n "$(get_container_id "${ELASTICSEARCH_CONTAINER_NAME}")" ] || RESTART_COMMUNITY_SERVER="true"
}

install_elasticsearch() {
    local ELASTICSEARCH_ID PUBLISH_PORTS="${USE_AS_EXTERNAL_SERVER}"
    ELASTICSEARCH_ID=$(get_container_id "${ELASTICSEARCH_CONTAINER_NAME}")
    if [ -n "${ELASTICSEARCH_ID}" ]; then
        if ! elasticsearch_is_outdated; then
            start_installed_container ELASTICSEARCH "${ELASTICSEARCH_ID}"
            return
        fi
        # The ports of a container installed with --useasexternalserver true stay unless this run passes the option
        if [ -z "${USE_AS_EXTERNAL_SERVER}" ] && [[ "$(docker inspect --format='{{json .HostConfig.PortBindings}}' "${ELASTICSEARCH_ID}")" == *'"9200/tcp"'* ]]; then
            PUBLISH_PORTS="true"
        fi
        # Community Server builds the index again, so an unmounted one is not a loss
        warn_about_lost_data "${ELASTICSEARCH_CONTAINER_NAME}" /usr/share/elasticsearch/data
        remove_container "${ELASTICSEARCH_CONTAINER_NAME}"
    fi
    run_elasticsearch "${PUBLISH_PORTS}"
}

# Containers created without this option crash on hosts with cgroup v2, so an update replaces them even with the same version
elasticsearch_is_outdated() {
    [ "${UPDATE}" = "true" ] || return 1
    [ "$(get_container_env "${ELASTICSEARCH_CONTAINER_NAME}" JDK_JAVA_OPTIONS)" != "-XX:-UseContainerSupport" ] ||
        needs_replacement "${ELASTICSEARCH_CONTAINER_NAME}" "${ELASTICSEARCH_IMAGE_NAME}" "${ELASTICSEARCH_VERSION}"
}

# run_elasticsearch <true to publish its ports>
run_elasticsearch() {
    local HEAP_SIZE="1g" ARGS=()
    [ "$(total_memory)" -le 12228 ] || HEAP_SIZE="4g"
    ARGS+=(-e "discovery.type=single-node"
           -e "bootstrap.memory_lock=true"
           -e "ingest.geoip.downloader.enabled=false"
           -e "ES_JAVA_OPTS=-Xms${HEAP_SIZE} -Xmx${HEAP_SIZE} -Dlog4j2.formatMsgNoLookups=true -XX:-UseContainerSupport"
           -e "JDK_JAVA_OPTIONS=-XX:-UseContainerSupport"
           -e "indices.fielddata.cache.size=30%"
           -e "indices.memory.index_buffer_size=30%"
           --ulimit "nofile=65535:65535"
           --ulimit "memlock=-1:-1")
    [ "$1" != "true" ] || ARGS+=(-p 9200:9200 -p 9300:9300)
    ARGS+=(-v "${BASE_DIR}/elasticsearch/data:/usr/share/elasticsearch/data")

    # Elasticsearch runs as the user 1000 and cannot write to a directory that Docker creates: AccessDeniedException
    mkdir -p "${BASE_DIR}/elasticsearch/data"
    chown -R 1000:1000 "${BASE_DIR}/elasticsearch"
    start_new_container ELASTICSEARCH "${ELASTICSEARCH_CONTAINER_NAME}" "${ARGS[@]}" "${ELASTICSEARCH_IMAGE_NAME}:${ELASTICSEARCH_VERSION}"
}

# Prints the host of the search: the external host when there is one, else the container of this installer
get_elasticsearch_host() {
    if [ -z "${ELASTICSEARCH_HOST}" ] && [ -n "$(get_container_id "${ELASTICSEARCH_CONTAINER_NAME}")" ]; then
        echo "${ELASTICSEARCH_CONTAINER_NAME}"
    else
        echo "${ELASTICSEARCH_HOST}"
    fi
}
