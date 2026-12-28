#!/bin/bash

set -e

# The entry scripts of earlier releases do not load all the shared helpers
declare -F limit_nginx_workers >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

# The root password that this installer set, readable only by root: a run that follows a failed one needs it, because Community Server does not have it yet
MYSQL_PASSWORD_FILE="/etc/${package_sysname}/communityserver/.private/mysql-root-password"

update_docs() {
    local INSTALLED_PACKAGE
    INSTALLED_PACKAGE=$(installed_docs_package)
    if [ "$INSTALLATION_TYPE" = "GROUPS" ] || [ "$INSTALLED_PACKAGE" != "$(docs_package_name "$INSTALLATION_TYPE")" ]; then
        # Groups has no Docs, and install_docs installs another edition
        yum -y remove "$INSTALLED_PACKAGE"
        DOCUMENT_SERVER_INSTALLED="false"
    else
        yum -y update "$INSTALLED_PACKAGE"
    fi
}

# The new packages of Community Server and XMPP own /var/www/onlyoffice as root, the released ones as onlyoffice, and rpm refuses a new one next to the other's old one, so both are updated in one transaction
update_servers() {
    local PACKAGES=()
    [ "$COMMUNITY_SERVER_INSTALLED" != "true" ] || PACKAGES+=("${package_sysname}-communityserver")
    [ "$XMPP_SERVER_INSTALLED" != "true" ] || PACKAGES+=("${package_sysname}-xmppserver")
    [ "${#PACKAGES[@]}" -eq 0 ] || yum -y update "${PACKAGES[@]}"
}

# Finds the password that MySQL has from an earlier run: the given one, the saved one or the one that earlier installers set everywhere
find_mysql_root_password() {
    local PASSWORD
    for PASSWORD in "${MYSQL_SERVER_PASS:-}" "$(cat "$MYSQL_PASSWORD_FILE" 2>/dev/null)" "bbThb75KEvbxczk2019!"; do
        if [ -n "$PASSWORD" ] && mysql_with_password "$PASSWORD" "-u$MYSQL_SERVER_USER" -e ";" >/dev/null 2>&1; then
            MYSQL_SERVER_PASS="$PASSWORD"
            return 0
        fi
    done
    return 1
}

# Replaces the temporary root password that a new MySQL wrote to its log
set_mysql_root_password() {
    local TEMPORARY_PASSWORD
    TEMPORARY_PASSWORD=$(grep "temporary password" /var/log/mysqld.log 2>/dev/null | tail -1 | awk '{ print $NF }')
    # The fixed prefix satisfies the password policy of MySQL
    MYSQL_SERVER_PASS="${MYSQL_SERVER_PASS:-Aa1_$(random_string 20)}"
    install -d -m 700 "$(dirname "$MYSQL_PASSWORD_FILE")"
    ( umask 077; printf '%s\n' "$MYSQL_SERVER_PASS" > "$MYSQL_PASSWORD_FILE" )
    # The new password goes through stdin, so no command line shows it
    mysql_with_password "$TEMPORARY_PASSWORD" --connect-expired-password "-u$MYSQL_SERVER_USER" -D mysql \
        <<< "ALTER USER '${MYSQL_SERVER_USER}'@'localhost' IDENTIFIED WITH caching_sha2_password BY '${MYSQL_SERVER_PASS}';" || {
        rm -f "$MYSQL_PASSWORD_FILE"
        die "could not set the MySQL root password. If this MySQL was installed earlier, run the installer again with its root password in the environment variable MYSQL_SERVER_PASS"
    }
    echo "The MySQL root password is saved in ${MYSQL_PASSWORD_FILE}"
    systemctl restart mysqld
}

install_docs() {
    local DOCS_PACKAGE
    DOCS_PACKAGE=$(docs_package_name "$INSTALLATION_TYPE")
    JWT_SECRET=$(docs_jwt_secret)
    JWT_HEADER=$(docs_jwt_header)
    # The scripts of the package read these settings
    export DS_PORT="${DS_PORT:-8083}" JWT_ENABLED="${JWT_ENABLED:-true}" JWT_SECRET JWT_HEADER

    if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
        # setup_docs_db would use a saved or a random password, Workspace keeps the default one
        DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}
        setup_docs_db "${DS_DB_HOST:-localhost}"
    fi

    yum -y install "$DOCS_PACKAGE"
    configure_docs "$DOCS_PACKAGE"
}

install_control_panel() {
    export CONTROLPANEL_DB_PORT="${CONTROLPANEL_DB_PORT:-8082}"
    yum -y install "${package_sysname}-controlpanel"
}

# Installs a server and answers the MySQL questions of its configure script. communityserver-configure.sh and xmppserver-configure.sh ask only these four, in this order, and read nothing else from stdin: install_server <communityserver|xmppserver>
install_server() {
    yum -y install "${package_sysname}-$1"
    printf '%s\n' "$MYSQL_SERVER_HOST" "$MYSQL_SERVER_DB_NAME" "$MYSQL_SERVER_USER" "$MYSQL_SERVER_PASS" | "$1-configure.sh" || die "$1-configure.sh failed"
}

open_firewall() {
    if systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --zone=public --add-service=http
        firewall-cmd --permanent --zone=public --add-service=https
        systemctl restart firewalld.service
    elif package_installed firewalld; then
        warn "firewalld is not running: allow the http and https services in it before you start it"
    fi
}

print_title "INSTALL APP"

configure_redis "$REDIS_PACKAGE" "/etc/${REDIS_PACKAGE}.conf" "/etc/${REDIS_PACKAGE}/${REDIS_PACKAGE}.conf"
start_services "$REDIS_PACKAGE" mysqld elasticsearch
if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
    # The update of Docs would wait for a stopped RabbitMQ forever, so a service that does not start ends the installation here
    start_services rabbitmq-server postgresql
    # A running server applies the rules changed by install-preq.sh only after a reload, which a role created by install_docs needs too
    reload_postgresql
    repair_docs_db_login
fi

if [ "$UPDATE" = "true" ]; then
    [ "$CONTROL_PANEL_INSTALLED" != "true" ] || yum -y update "${package_sysname}-controlpanel"
    [ "$DOCUMENT_SERVER_INSTALLED" != "true" ] || update_docs
    if [ "$INSTALLATION_TYPE" = "GROUPS" ] && [ "$XMPP_SERVER_INSTALLED" = "true" ]; then
        yum -y remove "${package_sysname}-xmppserver"
        XMPP_SERVER_INSTALLED="false"
    fi
fi

MYSQL_SERVER_DB_NAME=${MYSQL_SERVER_DB_NAME:-"${package_sysname}"}
MYSQL_SERVER_USER=${MYSQL_SERVER_USER:-"root"}
if [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
    read_community_server_connection
    migrate_mysql_accounts mysqld
else
    wait_cmd mysqladmin ping -u root --silent
    find_mysql_root_password || set_mysql_root_password
fi

[ "$INSTALLATION_TYPE" = "GROUPS" ] || [ "$DOCUMENT_SERVER_INSTALLED" != "false" ] || install_docs
[ "$CONTROL_PANEL_INSTALLED" != "false" ] || install_control_panel
[ "$UPDATE" != "true" ] || update_servers
[ "$COMMUNITY_SERVER_INSTALLED" != "false" ] || install_server communityserver
[ "$INSTALLATION_TYPE" = "GROUPS" ] || [ "$XMPP_SERVER_INSTALLED" != "false" ] || install_server xmppserver

limit_nginx_workers
[ "${MAKESWAP}" != "true" ] || make_swap_on_low_memory /app_swapfile
open_firewall
systemctl restart nginx
repair_openssh_after_openssl_upgrade

echo ""
echo "$RES_INSTALL_SUCCESS"
echo "$RES_PROPOSAL"
echo "$RES_QUESTIONS"
echo ""
