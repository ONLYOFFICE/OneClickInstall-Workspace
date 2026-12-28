#!/bin/bash

# Helpers for the images and containers that install.sh manages itself, on top of common/docker.sh. OneClickInstall-Docs and OneClickInstall-Workspace have the same file: change both copies, tests/lint/shared-files.sh compares them

# Exits when Docker is too old: --stop-timeout of docker run needs 1.13
check_docker_version() {
    local VERSION
    VERSION=$(docker -v | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1)
    version_at_least "${VERSION}" 1.13 || die "The outdated Docker version ${VERSION} has been found. Please update to the latest version."
}

# Exits on a distribution that Docker CE does not support: die_without_docker_ce <name in the address of the manual>
die_without_docker_ce() {
    die "Your operating system does not allow Docker CE installation. You can install Docker EE using the manual here - https://docs.docker.com/engine/installation/linux/$1/"
}

install_docker_on_rhel() {
    [ "${REV}" -gt 7 ] || die_without_docker_ce rhel
    # An update of Docker keeps podman
    is_command_exists docker || yum remove -y docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-engine podman runc >/dev/null
    yum install -y yum-utils
    yum-config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
    yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
}

install_docker() {
    case "${DIST}" in
        # dpkg cannot ask about an edited /etc/default/docker there: the script has no stdin
        Ubuntu | Debian | CentOS* | Fedora ) install_command curl; DPKG_FORCE=confold run_remote_bash https://get.docker.com ;;
        "Red Hat Enterprise Linux"* ) install_docker_on_rhel ;;
        altlinux ) install_command docker docker-io ;;
        openkylin ) install_command docker docker.io ;;
        SuSe ) die_without_docker_ce suse ;;
        * ) die "Docker could not be installed automatically. Please use this official instruction https://docs.docker.com/engine/installation/linux/other/ for its manual installation." ;;
    esac
    is_command_exists docker || die "error while installing docker"
    systemctl enable --now docker
}

# Succeeds when install_docker brings a newer version of the installed Docker
can_update_docker() {
    local DOCKER_COMMAND
    case "${DIST}" in
        Ubuntu | Debian | CentOS* | Fedora ) ;;
        "Red Hat Enterprise Linux"* ) [ "${REV}" -gt 7 ] || return 1 ;;
        * ) return 1 ;;
    esac
    # A snap or static binaries would stay on the host next to the new packages
    DOCKER_COMMAND=$(command -v docker)
    dpkg -S "${DOCKER_COMMAND}" >/dev/null 2>&1 || rpm -qf "${DOCKER_COMMAND}" >/dev/null 2>&1
}

# Installs Docker when the host has none and starts it
prepare_docker() {
    if is_command_exists docker; then
        check_docker_version
        service docker start
    else
        install_docker
    fi
}

# Prints the ID of a container, or nothing when there is no such container: get_container_id <container>
get_container_id() {
    docker inspect --type=container --format='{{.Id}}' "$1" 2>/dev/null
}

# Succeeds when this run leaves the installed container as it is, so it needs no new image: keeps_installed_container <container>
keeps_installed_container() {
    [ "${UPDATE}" != "true" ] && [ -n "$(get_container_id "$1")" ]
}

container_is_running() {
    docker ps --format '{{.Names}}' | grep -qxF -- "$1"
}

# Prints the value of an environment variable of a container: get_container_env <container> <variable>
get_container_env() {
    docker inspect --type=container --format='{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n "s/^$2=//p"
}

# Prints the image of a container: get_container_image <container>
get_container_image() {
    docker inspect --type=container --format='{{.Config.Image}}' "$1" 2>/dev/null
}

# Prints where a container publishes its port, as docker run -p takes it, one address in a line, or nothing when the port is closed: get_published_ports <container> <port>
get_published_ports() {
    local BINDINGS HOST_IP PORT_PATTERN="\"$2/tcp\":\\[([^]]*)" ADDRESS_PATTERN='^,?\{"HostIp":"([^"]*)","HostPort":"([0-9-]*)"\}'
    # The settings of a stopped container have them too, docker port does not answer for one
    BINDINGS=$(docker inspect --type=container --format='{{json .HostConfig.PortBindings}}' "$1" 2>/dev/null)
    [[ "${BINDINGS}" =~ ${PORT_PATTERN} ]] || return 0
    BINDINGS="${BASH_REMATCH[1]}"
    while [[ "${BINDINGS}" =~ ${ADDRESS_PATTERN} ]]; do
        BINDINGS="${BINDINGS#"${BASH_REMATCH[0]}"}"
        HOST_IP="${BASH_REMATCH[1]}"
        [[ "${HOST_IP}" != *:* ]] || HOST_IP="[${HOST_IP}]"
        # Docker chooses a free port for an empty one and for 0
        echo "${HOST_IP:+${HOST_IP}:}${BASH_REMATCH[2]:-0}"
    done
}

# The same, but only the first address, which a new container takes over: get_published_port <container> <port>
get_published_port() {
    get_published_ports "$@" | head -n 1
}

# Sets a variable to a setting of a container, when the container has it: restore_setting <variable> <container> <environment variable>
restore_setting() {
    local SETTING
    pause_xtrace
    SETTING=$(get_container_env "$2" "$3")
    [ -z "${SETTING}" ] || printf -v "$1" '%s' "${SETTING}"
    resume_xtrace
}

# The same, but only for a variable without a value
inherit_setting() {
    pause_xtrace
    [ -n "${!1}" ] || restore_setting "$@"
    resume_xtrace
}

# Succeeds when a container runs another image than the given one, or --skipversioncheck asks to replace it anyway: needs_replacement <container> <image name> <version>
needs_replacement() {
    [ "${SKIP_VERSION_CHECK}" = "true" ] || [ "$(get_container_image "$1")" != "$2:$3" ]
}

# Prints the mounts of a container as <host folder or volume>:<container folder>, without options such as :rw and without a slash at the end: get_container_binds <container>
get_container_binds() {
    # docker inspect ends its output with an empty line
    docker inspect --type=container --format='{{range .HostConfig.Binds}}{{println .}}{{end}}' "$1" | cut -d : -f 1,2 | sed -E '/^$/d; s#/+(:|$)#\1#g'
}

# Exits when an installed container does not keep its data in the folder that a new one gets: check_data_folder <container> <host folder:container folder>
check_data_folder() {
    [ -z "$(get_container_id "$1")" ] || get_container_binds "$1" | grep -qxF -- "$2" ||
        die "the new container would start without the data of $1, which does not keep ${2#*:} in ${2%%:*}"
}

# Warns about the data and the addresses that a new container does not get, because it mounts only the folders of the installer and has one address for a port: warn_about_lost_data <container> [volume that may be unmounted]...
warn_about_lost_data() {
    local CONTAINER="$1" HOST_FOLDER FOLDER VOLUME MOUNTED_FOLDERS=" " LOST_DATA="" SEVERAL_ADDRESSES='"([0-9]+)/tcp":\[\{[^]]*\},\{'
    shift
    while IFS=: read -r HOST_FOLDER FOLDER; do
        MOUNTED_FOLDERS+="${FOLDER} "
        case "${HOST_FOLDER}" in
            "${BASE_DIR}"/* | "${PRODUCT}"_docs_* | /sys/* | /var/run/* ) ;;
            * ) LOST_DATA+=" ${FOLDER} (mounted from ${HOST_FOLDER})" ;;
        esac
    done < <(get_container_binds "${CONTAINER}")
    for VOLUME in $(docker inspect --type=container --format='{{range $volume, $options := .Config.Volumes}}{{println $volume}}{{end}}' "${CONTAINER}"); do
        [[ "${MOUNTED_FOLDERS}$* " == *" ${VOLUME} "* ]] || LOST_DATA+=" ${VOLUME}"
    done
    [ -z "${LOST_DATA}" ] || warn "the new container does not get the data that ${CONTAINER} keeps outside of ${BASE_DIR}:${LOST_DATA}"
    [[ ! "$(docker inspect --type=container --format='{{json .HostConfig.PortBindings}}' "${CONTAINER}")" =~ ${SEVERAL_ADDRESSES} ]] ||
        warn "${CONTAINER} has port ${BASH_REMATCH[1]} open on several addresses, the new container does not keep them all: check its open ports after this run"
}

# Lets Docs save the open documents, it does not open any after this until it starts again
save_open_documents() {
    if docker exec "${DOCUMENT_CONTAINER_NAME}" test -x /usr/bin/documentserver-prepare4shutdown; then
        docker exec "${DOCUMENT_CONTAINER_NAME}" /usr/bin/documentserver-prepare4shutdown
    else
        docker exec "${DOCUMENT_CONTAINER_NAME}" bash /usr/bin/documentserver-prepare4shutdown.sh
    fi
}

remove_container() {
    echo "Removing the container $1"
    docker stop "$1"
    while true; do
        docker rm -f "$1"
        # The devicemapper storage of old Docker versions needs time after a removal: "devmapper: Unknown device"
        sleep 10
        [ -n "$(get_container_id "$1")" ] || break
    done
}

# Prints a quoted curl config line, so a credential reaches curl on stdin instead of its command line
curl_config_line() {
    local VALUE="${2//\\/\\\\}"
    printf '%s = "%s"\n' "$1" "${VALUE//\"/\\\"}"
}

# Prints the header that authorizes USERNAME, or anybody, to read the tags of an image on Docker Hub: docker_hub_authorization <image name>
docker_hub_authorization() {
    local TOKEN
    TOKEN=$({ [ -z "${USERNAME}" ] || [ -z "${PASSWORD}" ] || curl_config_line user "${USERNAME}:${PASSWORD}"; } \
        | curl -fs -K - "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$1:pull" | jq -r .token)
    echo "Authorization: Bearer ${TOKEN}"
}

# Prints the tags of an image: list_tags <address of the image in the registry API> [authorization header]
list_tags() {
    { [ -z "${2:-}" ] || curl_config_line header "$2"; } | curl -s -K - "$1/tags/list" | jq -r '.tags[]?'
}

# Sets a version variable without a value to the newest version of an image, get_available_version of the installer looks it up: resolve_version <variable> <image name> [the version has to be below this one]
resolve_version() {
    [ -z "${!1}" ] || return 0
    # Installed here: an exit inside the command substitution below would end only that
    install_command curl
    install_jq
    printf -v "$1" '%s' "$(get_available_version "$2" "${3:-}")"
}

# Prints why Docker is too old for an image, nothing when it is not: Docs images have zstd layers since 10.1, which Docker before 23.0 cannot unpack: old_docker_reason <image name> <version>
old_docker_reason() {
    local ENGINE_VERSION
    [[ "${1##*/}" == *documentserver* ]] || return 0
    version_at_least "$2" 10.1 || return 0
    # Podman can stand behind the docker command or its socket, it unpacks zstd and has versions of its own
    ! docker version 2>/dev/null | grep -q "Podman Engine" || return 0
    ENGINE_VERSION=$(docker info --format '{{.ServerVersion}}' 2>/dev/null)
    [ -z "${ENGINE_VERSION}" ] || version_at_least "${ENGINE_VERSION}" 23 ||
        echo "Docs images since 10.1 need Docker 23.0 or later, this host has Docker ${ENGINE_VERSION}"
}

# Exits when a newer Docker would not start on this host: 24 dropped the storage drivers aufs and overlay, 25 devicemapper, 23 to 28 some settings
check_docker_can_be_newer() {
    local STORAGE_DRIVER DAEMON_OPTIONS PROXY_SETTING REMOVED_SETTING
    STORAGE_DRIVER=$(docker info --format '{{.Driver}}' 2>/dev/null)
    case "${STORAGE_DRIVER}" in
        aufs | devicemapper | overlay ) die "$1. Newer versions do not start with its storage driver ${STORAGE_DRIVER}, so move to overlay2 before you update Docker. The move hides the installed containers: write down their settings (docker inspect), the next run needs them as options and no --update. See https://docs.docker.com/engine/storage/drivers/overlayfs-driver/" ;;
    esac
    # The unit of the new packages does not read /etc/default/docker, and it has dockerd in another folder than docker.io
    DAEMON_OPTIONS=$(ps -p "$(cat /var/run/docker.pid 2>/dev/null)" -o args= 2>/dev/null | sed -E 's/^[^ ]+//; s/ (-H|--host)[ =]fd:\/\///; s/ *--containerd[ =][^ ]+//; s/^ +//; s/ +$//')
    [ -z "${DAEMON_OPTIONS}" ] || die "$1. Its daemon runs with the options ${DAEMON_OPTIONS}, which the new version may lose or refuse: move them to /etc/docker/daemon.json before you update Docker"
    if grep -qs '^EnvironmentFile=.*/etc/default/docker' /lib/systemd/system/docker.service; then
        PROXY_SETTING=$(grep -soiE '^[[:space:]]*(https?|no)_proxy' /etc/default/docker | head -n 1)
        [ -z "${PROXY_SETTING}" ] || die "$1. The new version does not read ${PROXY_SETTING} from /etc/default/docker: move the proxy to a systemd drop-in before you update Docker, see https://docs.docker.com/engine/daemon/proxy/"
    fi
    REMOVED_SETTING=$(grep -soE '"(graph|cluster-store|cluster-advertise|oom-score-adjust|api-cors-header)"' /etc/docker/daemon.json | head -n 1)
    [ -z "${REMOVED_SETTING}" ] || die "$1. Newer versions do not start with the setting ${REMOVED_SETTING} in /etc/docker/daemon.json, so remove it before you update Docker (data-root replaces graph). See https://docs.docker.com/engine/deprecated/"
}

# Stops a running container after a function has prepared it: stop_prepared_container <container> [function]
stop_prepared_container() {
    container_is_running "$1" || return 0
    PREPARED_CONTAINER="$1"
    [ -z "${2:-}" ] || "$2"
    # Older versions of the installer left the default of 10 seconds, which is too short for a database
    docker stop -t 60 "$1"
    PREPARED_CONTAINER=""
}

# Prints the running containers that were started with --rm, or the others: running_containers <true|false>
running_containers() {
    docker ps --format '{{.Names}}' | xargs -r docker inspect --type=container --format='{{.HostConfig.AutoRemove}} {{.Name}}' | sed -n "s#^$1 /##p"
}

# Starts the containers that ran before the update of Docker, which itself starts only those with a restart policy
start_containers_again() {
    trap - EXIT
    timeout 60 bash -c 'until docker info >/dev/null 2>&1; do sleep 2; done' ||
        die "Docker does not start after the update, see journalctl -u docker. These containers ran before it: ${RUNNING_CONTAINERS//$'\n'/ }"
    # An interrupted preparation leaves the container running without its services
    [ -z "${PREPARED_CONTAINER:-}" ] || docker restart -t 60 "${PREPARED_CONTAINER}" >/dev/null
    xargs -r docker start <<< "${RUNNING_CONTAINERS}" >/dev/null || warn "not all containers that ran before the update of Docker have started again, see docker ps -a"
}

# Updates Docker when it is too old for an image and succeeds only then, or exits when the user does not agree to that: update_docker <image name> <version>
update_docker() {
    local REASON REMOVED_CONTAINERS MANUAL="https://docs.docker.com/engine/install/"
    REASON=$(old_docker_reason "$1" "$2")
    [ -n "${REASON}" ] || return 1
    check_docker_can_be_newer "${REASON}"
    can_update_docker || die "${REASON}. Update Docker and run this script again: ${MANUAL}"
    REMOVED_CONTAINERS=$(running_containers true | paste -sd ' ' -)
    [ -z "${REMOVED_CONTAINERS}" ] || warn "the update of Docker removes the containers that were started with --rm: ${REMOVED_CONTAINERS}"

    if [ -z "${UPDATE_DOCKER}" ] && [ "${NON_INTERACTIVE:-false}" != "true" ] && [ -t 0 ]; then
        echo "${REASON}."
        echo "The update of Docker restarts all containers of this host, also those of other applications."
        ! ask_yes_no "Update Docker now" || UPDATE_DOCKER="true"
    fi
    [ "${UPDATE_DOCKER}" = "true" ] || die "${REASON}. Run this script again with --updatedocker true to update Docker, this restarts all containers of this host, or update it yourself: ${MANUAL}"

    echo "Updating Docker..."
    # Read after the question, which may wait for long; the oldest first: a container may need the network of an older one
    RUNNING_CONTAINERS=$(running_containers false | tac)
    # Ctrl+C in the script of Docker ends the installer too
    trap start_containers_again EXIT
    stop_for_docker_update
    install_docker
    # A later "apt purge docker.io" would run this script of the replaced package and delete the data of the new Docker
    rm -f /var/lib/docker/nuke-graph-directory.sh
    # The new daemon does not start while the socket unit of the old package is active, and some packages leave the old daemon running
    if ! docker info >/dev/null 2>&1 || { [ -n "$(old_docker_reason "$1" "$2")" ] && version_at_least "$(dockerd --version | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1)" 23; }; then
        systemctl stop docker.socket docker.service
        systemctl reset-failed docker.socket docker.service
        systemctl start docker.service
    fi
    start_containers_again
    REASON=$(old_docker_reason "$1" "$2")
    [ -z "${REASON}" ] || die "Docker could not be updated, see the messages above. ${REASON}: ${MANUAL}"
}

# Pulls an image that the host does not have, or with "true" as the third argument also one that it has, because its tag may have moved: pull_image <image name> <version> [true|false]
pull_image() {
    local IMAGE="$1:$2" ATTEMPT PULL_ERROR
    [ -n "$1" ] && [ -n "$2" ] || die "Docker pull argument exception: repository=$1, tag=$2"
    if [ "${3:-false}" != "true" ] && docker images --format '{{.Repository}}:{{.Tag}}' | grep -qxF -- "${IMAGE}"; then
        return 0
    fi
    # The version tells the compression only on Docker Hub: latest may be an older version, and a copy in another registry may have gzip layers
    [[ ! "${IMAGE}" =~ ^onlyoffice/[^/:]+:[0-9.]+$ ]] || update_docker "$1" "$2"
    for ATTEMPT in 1 2 3; do
        # The output goes straight to the terminal, the error is needed below too
        ! { PULL_ERROR=$(set -o pipefail; docker pull "${IMAGE}" 2>&1 >&3 | tee >(cat >&2)); } 3>&1 || return 0
        if [[ "${PULL_ERROR}" == *"invalid tar header"* ]] && update_docker "$1" "$2"; then
            pull_image "$@"
            return
        fi
        [ "${ATTEMPT}" -eq 3 ] || warn "attempt ${ATTEMPT} to pull ${IMAGE} failed, trying again"
    done
    die "Failed to pull Docker image ${IMAGE}"
}

# Loads an image archive and prints the name:tag of one image in it. $2 is a part of the expected name, $3 the required tag, $4 the preferred tag, $5 the preferred name when $2 fits several images
load_image_archive() {
    local LOAD_OUTPUT IMAGE
    LOAD_OUTPUT=$(docker load -i "$1") || die "Failed to load the image archive $1"
    echo "${LOAD_OUTPUT}" >&2
    # The best image is sorted last: the expected name first of all, then the preferred tag, then the newest release
    IMAGE=$(sed -n 's/^Loaded image: //p' <<< "${LOAD_OUTPUT}" | awk -F: -v name="$2" -v required="${3:-}" -v preferred="${4:-}" -v edition="${5:-}" '
        required == "" || $NF == required {
            version = ($NF ~ /^[0-9]+([.][0-9]+)+$/) ? $NF : 0
            release = version != 0 && $NF !~ /^99[.]/
            named = (index($0, name) > 0) + (edition != "" && index($0, edition ":") > 0)
            wanted = preferred != "" && $NF == preferred
            print named, wanted, release, version, $0
        }' | sort -k1,1n -k2,2n -k3,3n -k4,4V | tail -n 1 | cut -d ' ' -f 5)
    [ -n "${IMAGE}" ] || die "The image archive $1 holds no image with the tag ${3:-<any>}"
    echo "${IMAGE}"
}

# Loads the archive that <prefix>_IMAGE_NAME names, then <prefix>_IMAGE_NAME and <prefix>_VERSION name the image from it: load_component_image <prefix> <argument 2 and the next ones of load_image_archive>...
load_component_image() {
    local IMAGE_VARIABLE="$1_IMAGE_NAME" VERSION_VARIABLE="$1_VERSION" LOADED_IMAGE
    LOADED_IMAGE=$(load_image_archive "${!IMAGE_VARIABLE}" "${@:2}") || exit 1
    printf -v "${IMAGE_VARIABLE}" '%s' "${LOADED_IMAGE%:*}"
    printf -v "${VERSION_VARIABLE}" '%s' "${LOADED_IMAGE##*:}"
}

# Starts a container in the network of the installer, Docker restarts it after a failure and a reboot: run_container <docker run argument>...
run_container() {
    docker run --net "${NETWORK}" -i -t -d --restart=always "$@"
}
