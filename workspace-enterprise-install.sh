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

PARAMS=(-it WORKSPACE_ENTERPRISE);
DOCKER="";
HELP="false";
LOCAL_SCRIPTS="false";
GIT_BRANCH="";
ENABLE_LOGGING="true";

# Untraced: the -p and -js branches would print the secrets in the xtrace output
XTRACE_STATE="";
[[ $- == *x* ]] && XTRACE_STATE="on";
set +x;
while [ "$1" != "" ]; do

	if [ "$1" == "-?" ] || [ "$1" == "-h" ] || [ "$1" == "--help" ]; then
		HELP="true";
		DOCKER="true";
		PARAMS+=(-ht workspace-enterprise-install.sh);
	fi

	if [ "$1" == "-log" ] || [ "$1" == "--logging" ]; then
		if [ "$2" == "true" ] || [ "$2" == "false" ]; then
			ENABLE_LOGGING=$2;
			shift 2;
			continue;
		fi
	fi

	if [ "$1" == "-ls" ] || [ "$1" == "--localscripts" ]; then
		if [ "$2" == "true" ] || [ "$2" == "false" ]; then
			LOCAL_SCRIPTS=$2;
		fi
	fi

	# The registry password and the JWT secret reach install.sh through the environment, so they are not on its command line; only install.sh gets them
	if [ "$1" == "-p" ] || [ "$1" == "--password" ]; then
		if [ "$2" != "" ]; then
			OCI_REGISTRY_PASSWORD="$2";
			shift 2;
			continue;
		fi
	fi

	if [ "$1" == "-js" ] || [ "$1" == "--jwtsecret" ]; then
		if [ "$2" != "" ]; then
			OCI_JWT_SECRET="$2";
			shift 2;
			continue;
		fi
	fi

	if [ "$1" == "-gb" ] || [ "$1" == "--gitbranch" ]; then
		if [ "$2" != "" ]; then
			GIT_BRANCH=$2;
		fi
	fi

	PARAMS+=("$1");
	shift
done
if [ -n "${XTRACE_STATE}" ]; then set -x; fi
unset XTRACE_STATE;

root_checking () {
	if [ ! $( id -u ) -eq 0 ]; then
		echo "To perform this action you must be logged in with root rights"
		exit 1;
	fi
}

command_exists () {
	type "$1" &> /dev/null;
}

install_curl () {
	if command_exists apt-get; then
		apt-get -y update
		apt-get -y -q install curl
	elif command_exists yum; then
		yum -y install curl
	fi

	if ! command_exists curl; then
		echo "command curl not found"
		exit 1;
	fi
}

read_installation_method () {
	echo "Select 'Y' to install ONLYOFFICE using Docker (recommended). Select 'N' to install it using RPM/DEB packages.";
	echo "Please note, that in case you select RPM/DEB installation, 'HTTPS' and 'Update' sections will be absent from the Control Panel.";
	echo "You will also need to manually install Mail Server and connect it to your ONLYOFFICE installation.";
	echo "See instructions in our Help Center: http://helpcenter.onlyoffice.com/server/docker/mail/connect-mail-server-to-community-server-via-portal-settings.aspx";
	# A closed stdin would repeat the question forever
	read -r -p "Install with Docker [Y/N/C]? " choice || [ -n "$choice" ] || { echo; echo "Error: no answer on stdin, run in a terminal or pipe the answer (echo N | bash workspace-enterprise-install.sh ...)" >&2; exit 1; }
	case "$choice" in
		y|Y )
			DOCKER="true";
		;;

		n|N )
			DOCKER="false";
		;;

		c|C )
			exit 0;
		;;

		* )
			echo "Please, enter Y, N or C to cancel";
		;;
	esac

	if [ "$DOCKER" == "" ]; then
		read_installation_method;
	fi
}

root_checking

if ! command_exists curl ; then
	install_curl;
fi

if [ "$HELP" == "false" ]; then
	read_installation_method;
fi

DOWNLOAD_URL_PREFIX="https://download.onlyoffice.com/install"
[ -n "${GIT_BRANCH}" ] && DOWNLOAD_URL_PREFIX="https://raw.githubusercontent.com/ONLYOFFICE/OneClickInstall-Workspace/${GIT_BRANCH}"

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
run_script () {
	local script_name=$1

	if [ "${LOCAL_SCRIPTS}" != "true" ]; then
		curl -fsSL --retry 3 -O "${DOWNLOAD_URL_PREFIX}/${script_name}" || { echo "Failed to download ${script_name}"; exit 1; }
	fi
	if [ "${ENABLE_LOGGING}" == "true" ]; then
		run_with_log "${script_name}" "${PARAMS[@]}"
	else
		bash "${script_name}" "${PARAMS[@]}" && EXIT_CODE=0 || EXIT_CODE=$?
	fi
	[ "${LOCAL_SCRIPTS}" == "true" ] || rm -f "${script_name}"
	[ "${ENABLE_LOGGING}" != "true" ] || finish_log
	exit ${EXIT_CODE}
}

if [ "$DOCKER" == "true" ]; then
	# Exported by name, so the values stay out of the xtrace output
	export OCI_REGISTRY_PASSWORD OCI_JWT_SECRET;
	run_script install.sh
else
	if [ -f /etc/redhat-release ] ; then
		DIST=$(cat /etc/redhat-release |sed s/\ release.*//);
		REV=$(cat /etc/redhat-release | sed s/.*release\ // | sed s/\ .*//);

		REV_PARTS=(${REV//\./ });
		REV=${REV_PARTS[0]};

		if [[ "${DIST}" == CentOS* ]] && [ ${REV} -lt 7 ]; then
			echo "CentOS 7 or later is required";
			exit 1;
		fi

		run_script install-RedHat.sh
	elif [ -f /etc/debian_version ] ; then
		run_script install-Debian.sh
	else
		echo "Not supported OS";
		exit 1;
	fi
fi
