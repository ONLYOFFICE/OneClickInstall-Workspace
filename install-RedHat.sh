#!/bin/bash

set -e

package_manager="yum"
package_sysname="onlyoffice"
DS_COMMON_NAME="onlyoffice"
RES_APP_INSTALLED="is already installed"
RES_APP_CHECK_PORTS="uses ports"
RES_CHECK_PORTS="please, make sure that the ports are free."
RES_INSTALL_SUCCESS="Thank you for installing ONLYOFFICE."
RES_PROPOSAL="You can now configure your portal using the Control Panel"
RES_QUESTIONS="In case you have any questions contact us via http://support.onlyoffice.com or visit our forum at http://community.onlyoffice.com"
RES_MARIADB="To continue the installation, you need to remove MariaDB"
RES_CHOICE="Please, enter Y or N"
RES_CHOICE_INSTALLATION="Continue installation [Y/N]? "

res_unsupported_version() {
    RES_UNSPPORTED_VERSION="You have an unsupported version of $DIST installed"
    RES_SELECT_INSTALLATION="Select 'N' to cancel the ONLYOFFICE installation (recommended). Select 'Y' to continue installing ONLYOFFICE"
    RES_ERROR_REMINDER="Please note, that if you continue with the installation, there may be errors"
}

res_rabbitmq_update() {
    RES_RABBITMQ_VERSION="You have an old version of RabbitMQ installed. The update will cause the RabbitMQ database to be deleted."
    RES_RABBITMQ_REMINDER="If you use the database only in the ONLYOFFICE configuration, then the update will be safe for you."
    RES_RABBITMQ_INSTALLATION="Select 'Y' to install the new version of RabbitMQ (recommended). Select 'N' to keep the current version of RabbitMQ."
}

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
        -* ) echo "Warning: unknown parameter $1 is ignored" >&2; case $2 in [!-]* | *[!a-z_?-]* ) shift ;; esac ;;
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

load_part common/lib.sh

validate_choice --installationtype "${INSTALLATION_TYPE}" GROUPS WORKSPACE WORKSPACE_ENTERPRISE
validate_bool --update "${UPDATE}"
validate_bool --localscripts "${LOCAL_SCRIPTS}"
validate_bool --skiphardwarecheck "${SKIP_HARDWARE_CHECK}"
validate_bool --makeswap "${MAKESWAP}"

# Check architecture, OS and hardware support before the host is modified
load_part install-RedHat/tools.sh

cat > /etc/yum.repos.d/onlyoffice.repo <<END
[onlyoffice]
name=onlyoffice repo
baseurl=https://download.onlyoffice.com/repo/centos/main/noarch/
gpgcheck=1
gpgkey=https://download.onlyoffice.com/GPG-KEY-ONLYOFFICE
enabled=1
END

export MYSQL_SERVER_HOST="127.0.0.1"

load_part install-RedHat/bootstrap.sh
load_part common/check-ports.sh
load_part common/swap.sh
load_part common/docs-db.sh
load_part common/rpm.sh
load_part install-RedHat/install-preq.sh
load_part install-RedHat/install-app.sh
