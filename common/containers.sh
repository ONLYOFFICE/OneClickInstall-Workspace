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
    yum remove -y docker docker-client docker-client-latest docker-common docker-latest docker-latest-logrotate docker-logrotate docker-engine podman runc >/dev/null
    yum install -y yum-utils
    yum-config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
    yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
}

install_docker() {
    case "${DIST}" in
        Ubuntu | Debian | CentOS* | Fedora ) install_command curl; run_remote_bash https://get.docker.com ;;
        "Red Hat Enterprise Linux"* ) install_docker_on_rhel ;;
        altlinux ) install_command docker docker-io ;;
        openkylin ) install_command docker docker.io ;;
        SuSe ) die_without_docker_ce suse ;;
        * ) die "Docker could not be installed automatically. Please use this official instruction https://docs.docker.com/engine/installation/linux/other/ for its manual installation." ;;
    esac
    is_command_exists docker || die "error while installing docker"
    systemctl enable --now docker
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

# Prints the value of an environment variable of a container: get_container_env <container> <variable>
get_container_env() {
    docker inspect --type=container --format='{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n "s/^$2=//p"
}

# Prints the image of a container: get_container_image <container>
get_container_image() {
    docker inspect --type=container --format='{{.Config.Image}}' "$1" 2>/dev/null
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

# Warns about the data that a new container does not get, because it mounts only the folders of the installer: warn_about_lost_data <container> [volume that may be unmounted]...
warn_about_lost_data() {
    local CONTAINER="$1" HOST_FOLDER FOLDER VOLUME MOUNTED_FOLDERS=" " LOST_DATA=""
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

# Prints what to do when Docker is too old for an image: Docs images have zstd layers since 10.1, which Docker before 23.0 cannot unpack: old_docker_hint <image name> <version>
old_docker_hint() {
    local ENGINE_VERSION
    [[ "${1##*/}" == *documentserver* ]] || return 0
    version_at_least "$2" 10.1 || return 0
    # Podman can stand behind the docker command or its socket, it unpacks zstd and has versions of its own
    ! docker version 2>/dev/null | grep -q "Podman Engine" || return 0
    ENGINE_VERSION=$(docker info --format '{{.ServerVersion}}' 2>/dev/null)
    [ -z "${ENGINE_VERSION}" ] || version_at_least "${ENGINE_VERSION}" 23 ||
        echo "Docs images since 10.1 need Docker 23.0 or later, this host has Docker ${ENGINE_VERSION}. Newer versions do not start with the storage drivers aufs, devicemapper and overlay: if docker info shows one of them, write down the settings of the installed containers (docker inspect) and move to overlay2 first. The move hides the containers, so the next run then needs these settings as options and no --update. Update Docker and run this script again: https://docs.docker.com/engine/install/ or, on Debian, Ubuntu, CentOS and Fedora, curl -fsSL https://get.docker.com | sh"
}

# Pulls an image that the host does not have, or with "true" as the third argument also one that it has, because its tag may have moved: pull_image <image name> <version> [true|false]
pull_image() {
    local IMAGE="$1:$2" ATTEMPT OLD_DOCKER
    [ -n "$1" ] && [ -n "$2" ] || die "Docker pull argument exception: repository=$1, tag=$2"
    if [ "${3:-false}" != "true" ] && docker images --format '{{.Repository}}:{{.Tag}}' | grep -qxF -- "${IMAGE}"; then
        return 0
    fi
    # The version tells the compression only on Docker Hub: latest may be an older version, and a copy in another registry may have gzip layers
    OLD_DOCKER=$(old_docker_hint "$1" "$2")
    [[ -z "${OLD_DOCKER}" || ! "${IMAGE}" =~ ^onlyoffice/[^/:]+:[0-9.]+$ ]] || die "${OLD_DOCKER}"
    for ATTEMPT in 1 2 3; do
        ! docker pull "${IMAGE}" || return 0
        [ "${ATTEMPT}" -eq 3 ] || warn "attempt ${ATTEMPT} to pull ${IMAGE} failed, trying again"
    done
    die "Failed to pull Docker image ${IMAGE}${OLD_DOCKER:+. If the message above is about an invalid tar header, this is the reason: ${OLD_DOCKER}}"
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
