#!/bin/bash

set -e

package_sysname="onlyoffice"
DS_COMMON_NAME="onlyoffice"
RES_APP_INSTALLED="is already installed"
RES_APP_CHECK_PORTS="uses ports"
RES_CHECK_PORTS="please, make sure that the ports are free."
RES_INSTALL_SUCCESS="Thank you for installing ONLYOFFICE."
RES_PROPOSAL="You can now configure your portal using the Control Panel"
RES_QUESTIONS="In case you have any questions contact us via http://support.onlyoffice.com or visit our forum at http://community.onlyoffice.com"

# Not taken from the environment
MAKESWAP="true"

while [ "$1" != "" ]; do
    case $1 in
        -h | '-?' | --help ) ;;
        # Only whether a value is present goes to the check, a secret value would show in the xtrace output
        -* ) [ -n "${2:+set}" ] || { echo "Error: Missing value for ${1%%=*}" >&2; exit 1; } ;;
    esac

    case $1 in
        -it | --installationtype | --installation_type ) INSTALLATION_TYPE=${2^^}; shift ;;
        -u | --update ) UPDATE=$2; shift ;;
        -ls | --localscripts ) LOCAL_SCRIPTS=$2; shift ;;
        -gb | --gitbranch ) GIT_BRANCH=$2; shift ;;
        -skiphc | --skiphardwarecheck ) SKIP_HARDWARE_CHECK=$2; shift ;;
        -ms | --makeswap ) MAKESWAP=$2; shift ;;
        -h | '-?' | --help )
            echo "  Usage $0 [PARAMETER] [[PARAMETER], ...]"
            echo "    Parameters:"
            echo "      -it, --installationtype           installation type (GROUPS|WORKSPACE|WORKSPACE_ENTERPRISE)"
            echo "      -u, --update                      use to update existing components (true|false)"
            echo "      -ls, --localscripts               use 'true' to run local scripts (true|false)"
            echo "      -gb, --gitbranch                  download scripts from the given git branch (ignored with -ls true)"
            echo "      -skiphc, --skiphardwarecheck      use to skip hardware check (true|false)"
            echo "      -ms, --makeswap                   make swap file (true|false)"
            echo "      -?, -h, --help                    this help"
            echo
            exit 0
        ;;
        # Secrets of the Docker version: the value is skipped even when it looks like a parameter, or the warning about it would print it
        -p | --password | -js | --jwtsecret | -mk | --machinekey | -mysqlrp | --mysqlrootpassword | -mysqlp | --mysqlpassword | -mysqlmp | --mysqlmailpassword )
            echo "Warning: $1 is a parameter of the Docker version, it is ignored" >&2; shift ;;
        # An unknown parameter becomes an error in the next release
        -*=* ) echo "Warning: unknown parameter ${1%%=*} is ignored" >&2 ;;
        # Its value is skipped too, or a secret that starts with - would be printed as one more parameter. The name of the next parameter is not a value
        -* ) echo "Warning: unknown parameter $1 is ignored" >&2; case $2 in '-?' ) ;; [!-]* | *[!a-z_-]* ) shift ;; esac ;;
    esac
    shift
done

INSTALLATION_TYPE="${INSTALLATION_TYPE:-WORKSPACE_ENTERPRISE}"
UPDATE="${UPDATE:-false}"
LOCAL_SCRIPTS="${LOCAL_SCRIPTS:-false}"
SKIP_HARDWARE_CHECK="${SKIP_HARDWARE_CHECK:-false}"

DOWNLOAD_URL_PREFIX="https://download.onlyoffice.com/install"
[ -n "${GIT_BRANCH}" ] && DOWNLOAD_URL_PREFIX="https://raw.githubusercontent.com/ONLYOFFICE/OneClickInstall-Workspace/${GIT_BRANCH}"

# Sources a part of the installer. Exits itself on errors: a call inside || or an if condition would switch off set -e for the whole part
load_part() {
    local PART_BODY

    if [ "${LOCAL_SCRIPTS}" = "true" ]; then
        source "$1"
        return 0
    fi
    PART_BODY=$(curl -fsSL --retry 3 --retry-delay 2 "${DOWNLOAD_URL_PREFIX}/$1") || { echo "Error: failed to download $1" >&2; exit 1; }
    [ -n "${PART_BODY}" ] || { echo "Error: downloaded $1 is empty" >&2; exit 1; }
    bash -n <<< "${PART_BODY}" || { echo "Error: downloaded $1 is not a valid script" >&2; exit 1; }
    source <(printf '%s\n' "${PART_BODY}")
}

# Suppress interactive apt/needrestart prompts during automated installs
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

# The parts of the installer and the repository keys are downloaded with curl
if ! command -v curl >/dev/null 2>&1; then
    # The timeout does not cover the lock of the package lists, which apt-daily can hold on a new host
    until apt-get -y update --allow-releaseinfo-change; do
        [ "${SECONDS}" -lt 60 ] || { echo "Error: the package lists could not be updated" >&2; exit 1; }
        sleep 5
    done
    apt-get -o DPkg::Lock::Timeout=60 install -yq curl
fi

load_part common/lib.sh
load_part common/deb.sh
load_part common/deb-repos.sh
load_part common/community-server.sh

validate_choice --installationtype "${INSTALLATION_TYPE}" GROUPS WORKSPACE WORKSPACE_ENTERPRISE
validate_bool --update "${UPDATE}"
validate_bool --localscripts "${LOCAL_SCRIPTS}"
validate_bool --skiphardwarecheck "${SKIP_HARDWARE_CHECK}"
validate_bool --makeswap "${MAKESWAP}"

# Check architecture, OS and hardware support before the host is modified
load_part install-Debian/tools.sh

trap resume_apt_timers EXIT
pause_apt_timers
wait_for_dpkg_lock

apt_get -y update --allow-releaseinfo-change
load_part install-Debian/bootstrap.sh

# add onlyoffice repo
echo "deb [signed-by=/usr/share/keyrings/onlyoffice.gpg] https://download.onlyoffice.com/repo/debian squeeze main" | tee /etc/apt/sources.list.d/onlyoffice.list
install_repo_key https://download.onlyoffice.com/GPG-KEY-ONLYOFFICE /usr/share/keyrings/onlyoffice.gpg

export LANG="en_US.UTF-8" LANGUAGE="en_US:en" LC_ALL="en_US.UTF-8"
export MYSQL_SERVER_HOST="127.0.0.1"

load_part common/check-ports.sh
load_part common/swap.sh
load_part common/docs-db.sh
load_part install-Debian/install-preq.sh
load_part install-Debian/install-app.sh
