#!/bin/bash

set -e

# (c) Copyright Ascensio System Limited 2010-2026
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# http://www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and limitations under the License.
# You can contact Ascensio System SIA by email at sales@onlyoffice.com

# The default edition. .github/workflows/s3-release.yml changes this line to publish groups-install.sh and workspace-enterprise-install.sh
INSTALLATION_TYPE="WORKSPACE"

PARAMS=()
DOCKER=""
LOCAL_SCRIPTS="false"
GIT_BRANCH=""
ENABLE_LOGGING="true"

# The published name of the wrapper for the chosen edition: $0 is bash when the wrapper comes from a pipe
script_name() {
    local NAME="${INSTALLATION_TYPE,,}-install.sh"
    echo "${NAME//_/-}"
}

# Untraced: the -p and -js branches would print the secrets in the xtrace output
XTRACE_STATE=""
[[ $- == *x* ]] && XTRACE_STATE="on"
set +x
while [ "$1" != "" ]; do
    case $1 in
        -it | --installationtype | --installation_type )
            if [ "$2" != "" ]; then
                INSTALLATION_TYPE=${2^^}
                shift 2
                continue
            fi
        ;;

        -log | --logging )
            if [ "$2" == "true" ] || [ "$2" == "false" ]; then
                ENABLE_LOGGING=$2
                shift 2
                continue
            fi
        ;;

        -ls | --localscripts )
            if [ "$2" == "true" ] || [ "$2" == "false" ]; then
                PARAMS+=("$1")
                LOCAL_SCRIPTS=$2
                shift
            fi
        ;;

        -gb | --gitbranch )
            if [ "$2" != "" ]; then
                PARAMS+=("$1")
                GIT_BRANCH=$2
                shift
            fi
        ;;

        # The registry password and the JWT secret reach install.sh through the environment, so they are not on its command line; only install.sh gets them
        -p | --password )
            if [ "$2" != "" ]; then
                OCI_REGISTRY_PASSWORD="$2"
                shift 2
                continue
            fi
        ;;

        -js | --jwtsecret )
            if [ "$2" != "" ]; then
                OCI_JWT_SECRET="$2"
                shift 2
                continue
            fi
        ;;

        "-?" | -h | --help )
            DOCKER="true"
            PARAMS+=(-ht "$(script_name)")
        ;;
    esac
    PARAMS+=("$1")
    shift
done
PARAMS=(-it "${INSTALLATION_TYPE}" "${PARAMS[@]}")
if [ -n "${XTRACE_STATE}" ]; then set -x; fi
unset XTRACE_STATE

command_exists() {
    type "$1" &>/dev/null
}

install_curl() {
    if command_exists apt-get; then
        apt-get -y update
        apt-get -y -q install curl
    elif command_exists yum; then
        yum -y install curl
    fi

    command_exists curl || { echo "command curl not found"; exit 1; }
}

read_installation_method() {
    echo "Select 'Y' to install ONLYOFFICE using Docker (recommended). Select 'N' to install it using RPM/DEB packages."
    if [ "${INSTALLATION_TYPE}" == "WORKSPACE_ENTERPRISE" ]; then
        echo "Please note, that in case you select RPM/DEB installation, 'HTTPS' and 'Update' sections will be absent from the Control Panel."
        echo "You will also need to manually install Mail Server and connect it to your ONLYOFFICE installation."
    else
        echo "Please note, that in case you select RPM/DEB installation, you will need to manually install Mail Server and connect it to your ONLYOFFICE installation."
    fi
    echo "See instructions in our Help Center: http://helpcenter.onlyoffice.com/server/docker/mail/connect-mail-server-to-community-server-via-portal-settings.aspx"
    while [ "${DOCKER}" == "" ]; do
        # A closed stdin would repeat the question forever
        read -r -p "Install with Docker [Y/N/C]? " choice || [ -n "$choice" ] || { echo; echo "Error: no answer on stdin, run in a terminal or pipe the answer (echo N | bash $(script_name) ...)" >&2; exit 1; }
        case "$choice" in
            y|Y ) DOCKER="true" ;;
            n|N ) DOCKER="false" ;;
            c|C ) exit 0 ;;
            * ) echo "Please, enter Y, N or C to cancel" ;;
        esac
    done
}

[ "$(id -u)" -eq 0 ] || { echo "To perform this action you must be logged in with root rights"; exit 1; }

command_exists curl || install_curl

[ -n "${DOCKER}" ] || read_installation_method

DOWNLOAD_URL_PREFIX="https://download.onlyoffice.com/install"
[ -n "${GIT_BRANCH}" ] && DOWNLOAD_URL_PREFIX="https://raw.githubusercontent.com/ONLYOFFICE/OneClickInstall-Workspace/${GIT_BRANCH}"

# The values of these parameters are masked in the log
LOG_SECRET_PARAMETERS="-p --password -js --jwtsecret -mk --machinekey -mysqlrp --mysqlrootpassword -mysqlp --mysqlpassword -mysqlmp --mysqlmailpassword"

# The log is optional: when the logging helpers cannot be loaded, the installation runs without it
if [ "${ENABLE_LOGGING}" == "true" ]; then
    LOGGING_SCRIPT="common/logging.sh"
    if [ "${LOCAL_SCRIPTS}" == "true" ]; then
        source "${LOGGING_SCRIPT}" || ENABLE_LOGGING="false"
    else
        LOGGING_SCRIPT_BODY=$(curl -fsSL --retry 3 "${DOWNLOAD_URL_PREFIX}/${LOGGING_SCRIPT}") || LOGGING_SCRIPT_BODY=""
        if [ -n "${LOGGING_SCRIPT_BODY}" ] && bash -n <<< "${LOGGING_SCRIPT_BODY}"; then
            source <(printf '%s\n' "${LOGGING_SCRIPT_BODY}")
        else
            echo "Warning: failed to load ${LOGGING_SCRIPT}, the installation runs without a log" >&2
            ENABLE_LOGGING="false"
        fi
    fi
fi

# Runs the installer and exits with its code
run_script() {
    local SCRIPT="$1"

    if [ "${LOCAL_SCRIPTS}" != "true" ]; then
        curl -fsSL --retry 3 -O "${DOWNLOAD_URL_PREFIX}/${SCRIPT}" || { echo "Failed to download ${SCRIPT}"; exit 1; }
    fi
    if [ "${SCRIPT}" == "install.sh" ]; then
        local SECRET
        # An install.sh of an earlier release does not read these variables, it would install without the value and say nothing
        for SECRET in OCI_REGISTRY_PASSWORD OCI_JWT_SECRET; do
            [ -z "${!SECRET:+set}" ] || grep -q "${SECRET}" "${SCRIPT}" || {
                echo "Error: ${SCRIPT} is older than this script and cannot take --password and --jwtsecret from it, use scripts of the same version" >&2
                [ "${LOCAL_SCRIPTS}" == "true" ] || rm -f "${SCRIPT}"
                exit 1
            }
        done
    elif [ -n "${OCI_REGISTRY_PASSWORD:+set}${OCI_JWT_SECRET:+set}" ]; then
        echo "Warning: --password and --jwtsecret are parameters of the Docker version, they are ignored" >&2
    fi
    if [ "${ENABLE_LOGGING}" == "true" ]; then
        run_with_log "${SCRIPT}" "${PARAMS[@]}"
    else
        bash "${SCRIPT}" "${PARAMS[@]}" && EXIT_CODE=0 || EXIT_CODE=$?
    fi
    [ "${LOCAL_SCRIPTS}" == "true" ] || rm -f "${SCRIPT}"
    [ "${ENABLE_LOGGING}" != "true" ] || finish_log
    exit "${EXIT_CODE}"
}

if [ "${DOCKER}" == "true" ]; then
    # Exported by name, so the values stay out of the xtrace output
    export OCI_REGISTRY_PASSWORD OCI_JWT_SECRET
    run_script install.sh
elif [ -f /etc/redhat-release ]; then
    run_script install-RedHat.sh
elif [ -f /etc/debian_version ]; then
    run_script install-Debian.sh
else
    echo "Not supported OS"
    exit 1
fi
