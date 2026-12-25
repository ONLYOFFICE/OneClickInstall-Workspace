#!/bin/bash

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

# Installs ONLYOFFICE Workspace with Docker: this file loads its parts from the folder install-Docker and starts them.
# The environment can have OCI_REGISTRY_PASSWORD and OCI_JWT_SECRET, the values of --password and --jwtsecret, which every user sees in a command line, and GIT_BRANCH, the value of --gitbranch.
# workspace-install.sh looks for the names OCI_REGISTRY_PASSWORD and OCI_JWT_SECRET in this file before it passes the secrets, keep them here

DOWNLOAD_URL_PREFIX="https://download.onlyoffice.com/install"
LOCAL_SCRIPTS="false"

# These two choose where the parts come from, so they are read before the parts parse all the arguments. Other values are not assigned, a password would show in the xtrace output
for ((ARGUMENT_INDEX = 1; ARGUMENT_INDEX < $#; ARGUMENT_INDEX++)); do
    VALUE_INDEX=$((ARGUMENT_INDEX + 1))
    case "${!ARGUMENT_INDEX}" in
        -gb | --gitbranch ) GIT_BRANCH="${!VALUE_INDEX}" ;;
        -ls | --localscripts ) LOCAL_SCRIPTS="${!VALUE_INDEX}" ;;
    esac
done
[ -z "${GIT_BRANCH}" ] || DOWNLOAD_URL_PREFIX="https://raw.githubusercontent.com/ONLYOFFICE/OneClickInstall-Workspace/${GIT_BRANCH}"

# Loads a part from the folder of this script or from the download server: load_part <path>
load_part() {
    local PART_FILE
    if [ "${LOCAL_SCRIPTS}" = "true" ]; then
        source "$(dirname "${BASH_SOURCE[0]}")/$1" || { echo "Error: failed to load $1, --localscripts true needs the folders common and install-Docker next to this script" >&2; exit 1; }
        return
    fi
    PART_FILE=$(mktemp) || exit 1
    if ! curl -fsSL --retry 3 --retry-delay 2 "${DOWNLOAD_URL_PREFIX}/$1" -o "${PART_FILE}" || [ ! -s "${PART_FILE}" ] || ! bash -n "${PART_FILE}"; then
        rm -f "${PART_FILE}"
        echo "Error: failed to download ${DOWNLOAD_URL_PREFIX}/$1" >&2
        exit 1
    fi
    source "${PART_FILE}"
    rm -f "${PART_FILE}"
}

if [ "${LOCAL_SCRIPTS}" != "true" ] && ! command -v curl >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
        apt-get -y update
        apt-get -y -q install curl
    elif command -v yum >/dev/null 2>&1; then
        yum -y install curl
    fi
fi

load_part install-Docker/main.sh

# The call would print the secrets among the arguments in the xtrace output, main turns it on again when they are parsed
XTRACE_STATE=""
[[ $- != *x* ]] || XTRACE_STATE="on"
set +x
main "$@"
