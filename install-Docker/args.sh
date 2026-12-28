#!/bin/bash

# Default settings and command line parameters of install.sh

PRODUCT="onlyoffice"
BASE_DIR="/app/${PRODUCT}"
NETWORK="${PRODUCT}"
SWAPFILE="/${PRODUCT}_swapfile"
MACHINEKEY_PARAM="${PRODUCT^^}_CORE_MACHINEKEY"

COMMUNITY_CONTAINER_NAME="onlyoffice-community-server"
DOCUMENT_CONTAINER_NAME="onlyoffice-document-server"
MAIL_CONTAINER_NAME="onlyoffice-mail-server"
CONTROLPANEL_CONTAINER_NAME="onlyoffice-control-panel"
ELASTICSEARCH_CONTAINER_NAME="onlyoffice-elasticsearch"
MYSQL_CONTAINER_NAME="onlyoffice-mysql-server"

COMMUNITY_IMAGE_NAME="onlyoffice/communityserver"
# The installation type chooses it unless --documentimage is passed
DOCUMENT_IMAGE_NAME=""
MAIL_IMAGE_NAME="onlyoffice/mailserver"
CONTROLPANEL_IMAGE_NAME="onlyoffice/controlpanel"
ELASTICSEARCH_IMAGE_NAME="onlyoffice/elasticsearch"
MYSQL_IMAGE_NAME="mysql"

COMMUNITY_VERSION=""
DOCUMENT_VERSION=""
MAIL_VERSION=""
CONTROLPANEL_VERSION=""
ELASTICSEARCH_VERSION="7.16.3"
MYSQL_VERSION="8.4.0"
# An update that finds no MySQL container takes over the database files of an old Community Server, which had this version
COMMUNITY_MYSQL_VERSION="5.5"
# Docs 10.0.5+ keeps docservice (:8000) on loopback, and Community Server up to this build still waits for it there
COMMUNITY_VERSION_NEEDS_DOCSERVICE_PORT="12.9.1.1989"
DOCUMENT_VERSION_BELOW="10.0.5"

INSTALLATION_TYPE="WORKSPACE_ENTERPRISE"
INSTALL_COMMUNITY_SERVER="true"
INSTALL_DOCUMENT_SERVER="true"
INSTALL_MAIL_SERVER="true"
# Stays empty without the parameter: only a requested Elasticsearch opens its port to other hosts
INSTALL_ELASTICSEARCH=""
INSTALL_CONTROLPANEL="true"
UPDATE="false"
# Stays empty without the parameter: an update then keeps the published ports of the installed containers
USE_AS_EXTERNAL_SERVER=""
# The ports that the containers open to other hosts, as docker run -p takes them; empty ones stay closed
PUBLISHED_DOCS_PORT=""
PUBLISHED_DOCS_HTTPS_PORT=""
PUBLISHED_MAIL_API_PORT=""
PUBLISH_ELASTICSEARCH="false"

# Stays empty without the parameter: a stopped Community Server then keeps its port
COMMUNITY_PORT=""
HTTPS_PORT=443
COMMUNITY_HTTPS_PORT="${HTTPS_PORT}"
XMPP_PORT=5222
COMMUNITY_XMPP_PORT="${XMPP_PORT}"
MAIL_PORTS=(25 143 587 465 993 995 4190)
DOCUMENT_SERVER_HOST=""
MAIL_SERVER_API_HOST=""
MAIL_SERVER_DB_HOST=""
MAIL_DOMAIN_NAME=""
MAIL_IMAPSYNC_START_DATE="$(date +"%Y-%m-%dT%H:%M:%S")"
ELASTICSEARCH_HOST=""
ELASTICSEARCH_PORT="9200"
MYSQL_HOST=""
MYSQL_PORT="3306"
MYSQL_ROOT_USER="root"
# read_settings fills the empty ones
MYSQL_ROOT_PASSWORD=""
MYSQL_DATABASE="${PRODUCT}"
MYSQL_USER="${PRODUCT}_user"
MYSQL_PASSWORD=""
MYSQL_MAIL_DATABASE=""
MYSQL_MAIL_USER=""
MYSQL_MAIL_ROOT_PASSWORD=""
# The passwords of databases that earlier releases created
MYSQL_ROOT_DEFAULT_PASSWORD="my-secret-pw"
MYSQL_DEFAULT_PASSWORD="${PRODUCT}_pass"
# Control Panel has this password of the Mail Server user built in
MYSQL_MAIL_DEFAULT_PASSWORD="Isadmin123"

PARTNER_DATA_FILE=""
MAKESWAP="true"
NON_INTERACTIVE="false"
SKIP_HARDWARE_CHECK="false"
SKIP_VERSION_CHECK="false"
# Without a value the installer asks in a terminal
UPDATE_DOCKER=""
SKIP_DOMAIN_CHECK="false"
HELP_TARGET="install.sh"

# What the components learn from each other during the installation
START_FAILED="false"
RESTART_COMMUNITY_SERVER="false"
MOVE_COMMUNITY_SERVER_DATABASE="false"
MOVE_MAIL_SERVER_DATABASE="false"
ACTIVATE_COMMUNITY_SERVER_TRIAL="false"

JWT_ENABLED=""
JWT_HEADER=""
CORE_MACHINEKEY=""
HUB=""
USERNAME=""
# The entry scripts pass the secrets in the environment, a command line parameter still wins
pause_xtrace
PASSWORD="${OCI_REGISTRY_PASSWORD:-}"
JWT_SECRET="${OCI_JWT_SECRET:-}"
resume_xtrace
unset OCI_REGISTRY_PASSWORD OCI_JWT_SECRET

# The caller keeps the values out of the xtrace output
parse_arguments() {
    local PARAMETER VARIABLE
    while [ "$1" != "" ]; do
        PARAMETER="$1"
        case "${PARAMETER}" in
            -ci | --communityimage ) VARIABLE="COMMUNITY_IMAGE_NAME" ;;
            -cv | --communityversion ) VARIABLE="COMMUNITY_VERSION" ;;
            -cp | --communityport ) VARIABLE="COMMUNITY_PORT" ;;
            -ics | --installcs | --installcommunityserver ) VARIABLE="INSTALL_COMMUNITY_SERVER" ;;
            -mk | --machinekey ) VARIABLE="CORE_MACHINEKEY" ;;
            -di | --documentimage ) VARIABLE="DOCUMENT_IMAGE_NAME" ;;
            -dv | --documentversion ) VARIABLE="DOCUMENT_VERSION" ;;
            -dip | --documentserverip ) VARIABLE="DOCUMENT_SERVER_HOST" ;;
            -ids | --installdocs | --installdocumentserver ) VARIABLE="INSTALL_DOCUMENT_SERVER" ;;
            -mi | --mailimage ) VARIABLE="MAIL_IMAGE_NAME" ;;
            -mv | --mailversion ) VARIABLE="MAIL_VERSION" ;;
            -mip | --mailserverip ) VARIABLE="MAIL_SERVER_API_HOST" ;;
            -mdbip | --mailserverdbip ) VARIABLE="MAIL_SERVER_DB_HOST" ;;
            -md | --maildomain ) VARIABLE="MAIL_DOMAIN_NAME" ;;
            -ims | --installmailserver ) VARIABLE="INSTALL_MAIL_SERVER" ;;
            -cpi | --controlpanelimage ) VARIABLE="CONTROLPANEL_IMAGE_NAME" ;;
            -cpv | --controlpanelversion ) VARIABLE="CONTROLPANEL_VERSION" ;;
            -icp | --installcontrolpanel ) VARIABLE="INSTALL_CONTROLPANEL" ;;
            -esi | --elasticsearchimage ) VARIABLE="ELASTICSEARCH_IMAGE_NAME" ;;
            -esv | --elasticsearchversion ) VARIABLE="ELASTICSEARCH_VERSION" ;;
            -esh | --elasticsearchhost ) VARIABLE="ELASTICSEARCH_HOST" ;;
            -esp | --elasticsearchport ) VARIABLE="ELASTICSEARCH_PORT" ;;
            -ies | --installelasticsearch ) VARIABLE="INSTALL_ELASTICSEARCH" ;;
            -mysqli | --mysqlimage ) VARIABLE="MYSQL_IMAGE_NAME" ;;
            -mysqlh | --mysqlhost ) VARIABLE="MYSQL_HOST" ;;
            -mysqlprt | --mysqlport ) VARIABLE="MYSQL_PORT" ;;
            -mysqlru | --mysqlrootuser ) VARIABLE="MYSQL_ROOT_USER" ;;
            -mysqlrp | --mysqlrootpassword ) VARIABLE="MYSQL_ROOT_PASSWORD" ;;
            -mysqld | --mysqldatabase ) VARIABLE="MYSQL_DATABASE" ;;
            -mysqlu | --mysqluser ) VARIABLE="MYSQL_USER" ;;
            -mysqlp | --mysqlpassword ) VARIABLE="MYSQL_PASSWORD" ;;
            -mysqlmd | --mysqlmaildatabase ) VARIABLE="MYSQL_MAIL_DATABASE" ;;
            -mysqlmu | --mysqlmailuser ) VARIABLE="MYSQL_MAIL_USER" ;;
            -mysqlmp | --mysqlmailpassword ) VARIABLE="MYSQL_MAIL_ROOT_PASSWORD" ;;
            -hub | --hub ) VARIABLE="HUB" ;;
            -un | --username ) VARIABLE="USERNAME" ;;
            -p | --password ) VARIABLE="PASSWORD" ;;
            -je | --jwtenabled ) VARIABLE="JWT_ENABLED" ;;
            -jh | --jwtheader ) VARIABLE="JWT_HEADER" ;;
            -js | --jwtsecret ) VARIABLE="JWT_SECRET" ;;
            -it | --installationtype | --installation_type ) VARIABLE="INSTALLATION_TYPE" ;;
            -u | --update ) VARIABLE="UPDATE" ;;
            -es | --useasexternalserver ) VARIABLE="USE_AS_EXTERNAL_SERVER" ;;
            -pdf | --partnerdatafile ) VARIABLE="PARTNER_DATA_FILE" ;;
            -ms | --makeswap ) VARIABLE="MAKESWAP" ;;
            -noni | --noninteractive ) VARIABLE="NON_INTERACTIVE" ;;
            -skiphc | --skiphardwarecheck ) VARIABLE="SKIP_HARDWARE_CHECK" ;;
            -skipvc | --skipversioncheck ) VARIABLE="SKIP_VERSION_CHECK" ;;
            -ud | --updatedocker ) VARIABLE="UPDATE_DOCKER" ;;
            -skipdc | --skipdomaincheck ) VARIABLE="SKIP_DOMAIN_CHECK" ;;
            -ht | --helptarget ) VARIABLE="HELP_TARGET" ;;
            # install.sh has read these two already, to load the parts
            -ls | --localscripts ) VARIABLE="LOCAL_SCRIPTS" ;;
            -gb | --gitbranch ) VARIABLE="GIT_BRANCH" ;;
            -h | "-?" | --help ) print_help; exit 0 ;;
            * ) die "Unknown parameter ${PARAMETER%%=*}" ;;
        esac
        require_value "${PARAMETER}" "$2"
        printf -v "${VARIABLE}" '%s' "$2"
        shift 2
    done
    INSTALLATION_TYPE="${INSTALLATION_TYPE^^}"
}

# Checks the values and applies the installation type
validate_arguments() {
    if [ "${USE_AS_EXTERNAL_SERVER}" = "true" ]; then
        PUBLISHED_DOCS_PORT="80"
        PUBLISHED_DOCS_HTTPS_PORT="${HTTPS_PORT}"
        PUBLISHED_MAIL_API_PORT="8081"
        # It has no password, so the option alone does not open it
        [ "${INSTALL_ELASTICSEARCH}" != "true" ] || PUBLISH_ELASTICSEARCH="true"
    fi
    INSTALL_ELASTICSEARCH="${INSTALL_ELASTICSEARCH:-true}"

    validate_choice --installationtype "${INSTALLATION_TYPE}" GROUPS WORKSPACE WORKSPACE_ENTERPRISE
    validate_choice --installcs "${INSTALL_COMMUNITY_SERVER}" true false pull
    validate_choice --installdocs "${INSTALL_DOCUMENT_SERVER}" true false pull
    validate_choice --installmailserver "${INSTALL_MAIL_SERVER}" true false pull
    validate_choice --installelasticsearch "${INSTALL_ELASTICSEARCH}" true false pull
    validate_choice --installcontrolpanel "${INSTALL_CONTROLPANEL}" true false pull
    validate_bool --update "${UPDATE}"
    validate_bool --makeswap "${MAKESWAP}"
    validate_bool --noninteractive "${NON_INTERACTIVE}"
    validate_bool --skiphardwarecheck "${SKIP_HARDWARE_CHECK}"
    validate_bool --skipversioncheck "${SKIP_VERSION_CHECK}"
    validate_bool --skipdomaincheck "${SKIP_DOMAIN_CHECK}"
    validate_bool --localscripts "${LOCAL_SCRIPTS}"
    [ -z "${UPDATE_DOCKER}" ] || validate_bool --updatedocker "${UPDATE_DOCKER}"
    [ -z "${USE_AS_EXTERNAL_SERVER}" ] || validate_bool --useasexternalserver "${USE_AS_EXTERNAL_SERVER}"
    [ -z "${JWT_ENABLED}" ] || validate_bool --jwtenabled "${JWT_ENABLED}"

    [ "${INSTALLATION_TYPE}" != "GROUPS" ] || { INSTALL_DOCUMENT_SERVER="false"; INSTALL_MAIL_SERVER="false"; }
}

print_help() {
    local LOGGING_HELP=""
    # Only the entry scripts parse --logging, so install.sh run directly does not offer it
    [ "${HELP_TARGET}" = "install.sh" ] || LOGGING_HELP=$'\n--logging                 <true|false>           Keep a compacted log if the installation fails (default: true)'
    cat <<HELP
  Usage: bash ${HELP_TARGET} [PARAMETER] [[PARAMETER], ...]

DOCKER REGISTRY AUTH:
--hub                     <DOMAIN>               DockerHub name (or registry domain)
--username                <USERNAME>             DockerHub username
--password                <PASSWORD>             DockerHub password (or OCI_REGISTRY_PASSWORD in the environment)

INSTALLATION MODE:
--installationtype        <GROUPS|WORKSPACE|WORKSPACE_ENTERPRISE>
                          Installation type
--update                  <true|false>           Update existing components

COMMUNITY SERVER OPTIONS:
--communityimage          <NAME>|<.tar.gz>       Community-Server image name or .tar.gz
--communityversion        <VERSION_TAG>          Community-Server version
--installcs               <true|false|pull>      Install / skip / pre-pull Community Server
--communityport           <PORT>                 External port (default: 80)
--machinekey              <KEY>                  Value for core.machinekey

DOCUMENT SERVER OPTIONS:
--documentimage           <NAME>|<.tar.gz>       Document-Server image name or .tar.gz
--documentversion         <VERSION_TAG>          Document-Server version
--installdocs             <true|false|pull>      Install/Update Document Server
--documentserverip        <IP>                   Document-Server IP (if external)
--useasexternalserver     <true|false>           Open the ports of Docs, Mail Server and its database to other hosts, those of Elasticsearch, which has no password, only with --installelasticsearch true. An update keeps the open ports, false closes those of the containers that it replaces

MAIL SERVER OPTIONS:
--mailimage               <NAME>|<.tar.gz>       Mail-Server image name or .tar.gz
--mailversion             <VERSION_TAG>          Mail-Server version
--installmailserver       <true|false|pull>      Install/Update Mail Server
--mailserverip            <IP>                   Mail-Server IP
--mailserverdbip          <IP>                   Mail-Server DB IP
--maildomain              <DOMAIN>               Mail domain name

ELASTICSEARCH OPTIONS:
--elasticsearchimage      <NAME>|<.tar.gz>       Elasticsearch image name or .tar.gz
--elasticsearchversion    <VERSION_TAG>          Elasticsearch version
--installelasticsearch    <true|false|pull>      Install/Update Elasticsearch
--elasticsearchhost       <HOST>                 Elasticsearch host
--elasticsearchport       <PORT>                 Elasticsearch port

CONTROL PANEL OPTIONS:
--controlpanelimage       <NAME>|<.tar.gz>       Control-Panel image name or .tar.gz
--controlpanelversion     <VERSION_TAG>          Control-Panel version
--installcontrolpanel     <true|false|pull>      Install/Update Control Panel

DATABASE (MySQL) OPTIONS:
--mysqlimage              <NAME>|<.tar.gz>       MySQL image name or .tar.gz
--mysqlhost               <HOST>                 MySQL host
--mysqlport               <PORT>                 MySQL port
--mysqlrootuser           <USER>                 MySQL root user
--mysqlrootpassword       <PASSWORD>             MySQL root password (default for a new database: random)
--mysqldatabase           <DB_NAME>              Community-Server DB name
--mysqluser               <USERNAME>             Community-Server DB user
--mysqlpassword           <PASSWORD>             Community-Server DB password (default for a new database: random)
--mysqlmaildatabase       <DB_NAME>              Mail-Server DB name
--mysqlmailuser           <USERNAME>             Mail-Server DB user
--mysqlmailpassword       <PASSWORD>             Mail-Server DB password (default for a new database that is open to other hosts: random)

JWT AUTHENTICATION:
--jwtenabled              <true|false>           Enable JWT validation
--jwtheader               <header_name>          HTTP header for JWT tokens (e.g., AuthorizationJwt)
--jwtsecret               <secret>               JWT secret key (default: random key)

ADVANCED OPTIONS:
--partnerdatafile         <FILE>                 Partner data file
--makeswap                <true|false>           Create swap file
--skiphardwarecheck       <true|false>           Skip hardware check
--noninteractive          <true|false>           Never ask questions: fail the hardware check, skip Mail Server without --maildomain, do not update an old Docker without --updatedocker (default: false)
--skipversioncheck        <true|false>           Skip version check during update
--updatedocker            <true|false>           Update Docker when the Docs image needs a newer one, this restarts all containers of the host (default: ask in a terminal)
--skipdomaincheck         <true|false>           Skip mail domain check
--localscripts            <true|false>           Use scripts from the current directory instead of downloading them
--gitbranch               <BRANCH>               Download scripts from the given git branch (ignored with --localscripts true)${LOGGING_HELP}

EXAMPLES:
    Install all components with default settings:
      sudo bash ${HELP_TARGET} --maildomain yourdomain.com

    Install all the components without Mail Server:
      sudo bash ${HELP_TARGET} --installmailserver false

    Install Document Server only. Skip the installation of Mail Server, Community Server and Control Panel:
      sudo bash ${HELP_TARGET} \\
        --installcs false \\
        --installdocs true \\
        --installcontrolpanel false \\
        --installmailserver false \\
        --useasexternalserver true

    Install Mail Server only. Skip the installation of Document Server, Community Server and Control Panel:
      sudo bash ${HELP_TARGET} \\
        --installcs false \\
        --installdocs false \\
        --installcontrolpanel false \\
        --installmailserver true \\
        --maildomain yourdomain.com \\
        --useasexternalserver true

    Install Community Server with Control Panel and connect it with Document Server installed on a different machine which has the 192.168.3.202 IP address, the installation there shows how to read the JWT secret:
      sudo bash ${HELP_TARGET} \\
        --installcs true \\
        --installcontrolpanel true \\
        --installdocs false \\
        --installmailserver false \\
        --documentserverip 192.168.3.202 \\
        --jwtsecret yoursecret

    Update all installed components. Stop the containers that need to be updated, remove them and run the latest versions of the corresponding components. The portal data should be picked up automatically:
      sudo bash ${HELP_TARGET} --update true

    Update Document Server only to version 4.4.2.20 and skip the update for all other components:
      sudo bash ${HELP_TARGET} \\
        --update true \\
        --documentversion 4.4.2.20 \\
        --installcs false \\
        --installcontrolpanel false \\
        --installmailserver false

    Update Community Server only to version 12.7.1.1942 and skip the update for all other components:
      sudo bash ${HELP_TARGET} \\
        --update true \\
        --communityversion 12.7.1.1942 \\
        --installdocs false \\
        --installcontrolpanel false \\
        --installmailserver false

    Update Mail Server only to version 1.6.27 and skip the update for all other components:
      sudo bash ${HELP_TARGET} \\
        --update true \\
        --mailversion 1.6.27 \\
        --installcs false \\
        --installdocs false \\
        --installcontrolpanel false

    Update Control Panel only to version 2.1.0.93 and skip the update for all other components:
      sudo bash ${HELP_TARGET} \\
        --update true \\
        --controlpanelversion 2.1.0.93 \\
        --installcs false \\
        --installdocs false \\
        --installmailserver false

HELP
}
