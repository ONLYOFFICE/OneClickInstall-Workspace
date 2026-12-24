#!/bin/bash

set -e

# The entry scripts of earlier releases do not load all the shared helpers
declare -F limit_nginx_workers >/dev/null || { echo "Error: a new version of the installer was released, download it again and start it" >&2; exit 1; }

reconfigure_community_server() {
    dpkg-reconfigure "${package_sysname}-communityserver"
}

# Prints the answer that the installed Docs package has to a question, or nothing: get_docs_answer <question>
get_docs_answer() {
    echo "GET $DS_COMMON_NAME/$1" | debconf-communicate 2>/dev/null | awk '$1 == 0 { sub(/^0 ?/, ""); print }'
}

# Installs another edition of Docs with the settings of the installed one: replace_docs_package <installed package> <new package>
replace_docs_package() {
    debconf-get-selections | grep "^$1[[:space:]]" | sed "s/^$1/$2/" | debconf-set-selections

    if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
        # Keep the database settings the installed documentserver already has and fall back to the defaults only without them
        DS_DB_NAME=${DS_DB_NAME:-$(get_docs_answer db-name)}
        DS_DB_USER=${DS_DB_USER:-$(get_docs_answer db-user)}
        DS_DB_HOST=${DS_DB_HOST:-$(get_docs_answer db-host)}
        DS_DB_HOST=${DS_DB_HOST:-localhost}
        DS_DB_PWD=${DS_DB_PWD:-$(get_docs_answer db-pwd)}
        DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}

        # The documentserver-ee postinst only connects to PostgreSQL, so the role and the database must exist before it
        setup_docs_db "$DS_DB_HOST"
        set_debconf "$2" "$DS_COMMON_NAME/db-host" string "$DS_DB_HOST"
        preseed_docs_db "$2"
    fi

    apt_get remove -yq "$1"
    apt_get install -yq "$2"
    reconfigure_community_server
}

update_docs() {
    local INSTALLED_PACKAGE DOCS_PACKAGE
    INSTALLED_PACKAGE=$(installed_docs_package)
    DOCS_PACKAGE=$(docs_package_name "$INSTALLATION_TYPE")

    if [ "$INSTALLATION_TYPE" = "GROUPS" ]; then
        # Groups has no Docs
        apt_get remove -yq "$INSTALLED_PACKAGE"
        reconfigure_community_server
    elif [ "$INSTALLED_PACKAGE" != "$DOCS_PACKAGE" ]; then
        replace_docs_package "$INSTALLED_PACKAGE" "$DOCS_PACKAGE"
    else
        apt_get install -y --only-upgrade "$DOCS_PACKAGE"
        # Re-apply the documentserver-ee settings (license path, trial) that communityserver skipped when configured earlier
        if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ] && [ "$COMMUNITY_SERVER_INSTALLED" = "true" ] && grep -Eq 'key="license\.file\.path"[[:space:]]+value[[:space:]]*=[[:space:]]*""' "/var/www/${package_sysname}/WebStudio/web.appsettings.config"; then
            reconfigure_community_server
        fi
    fi
}

update_community_server() {
    local CURRENT_VERSION AVAILABLE_VERSION
    CURRENT_VERSION=$(dpkg-query -W -f='${Version}' "${package_sysname}-communityserver")
    AVAILABLE_VERSION=$(apt-cache show "${package_sysname}-communityserver" | awk '/Version:/{print $2}' | sort -V | tail -n 1)

    apt_get install -o DPkg::options::="--force-confnew" -y --only-upgrade "${package_sysname}-communityserver" elasticsearch=7.16.3

    if [ "$CURRENT_VERSION" = "$AVAILABLE_VERSION" ] && [ "$CURRENT_MYSQL_VERSION" != "$AVAILABLE_MYSQL_VERSION" ]; then
        reconfigure_community_server
    fi
}

install_docs() {
    local DOCS_PACKAGE
    DOCS_PACKAGE=$(docs_package_name "$INSTALLATION_TYPE")
    # install_community_server passes the same JWT settings to its package, and Docs keeps those of its local.json from an earlier installation
    DS_JWT_ENABLED=${DS_JWT_ENABLED:-true}
    DS_JWT_SECRET=$(docs_jwt_secret)
    DS_JWT_HEADER=$(docs_jwt_header)

    set_debconf "$DOCS_PACKAGE" "$DS_COMMON_NAME/ds-port" string "${DS_PORT:-8083}"
    preseed_docs_jwt "$DOCS_PACKAGE"

    if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
        # setup_docs_db would use a saved or a random password, Workspace keeps the default one
        DS_DB_PWD=${DS_DB_PWD:-$DS_COMMON_NAME}
        # The package answers leave the database host at localhost
        setup_docs_db localhost
        preseed_docs_db "$DOCS_PACKAGE"
    fi

    apt_get install -yq "$DOCS_PACKAGE"
}

install_control_panel() {
    set_debconf "${package_sysname}-controlpanel" "${package_sysname}-controlpanel/port" string "${CP_PORT:-8082}"
    apt_get install -yq "${package_sysname}-controlpanel"
}

# Passes the MySQL settings to a package before its installation: preseed_mysql_connection <package>
preseed_mysql_connection() {
    set_debconf "$1" "$1/db-host" string "$MYSQL_SERVER_HOST"
    set_debconf "$1" "$1/db-user" string "$MYSQL_SERVER_USER"
    set_debconf "$1" "$1/db-pwd" password "$MYSQL_SERVER_PASS"
    set_debconf "$1" "$1/db-name" string "$MYSQL_SERVER_DB_NAME"
}

install_community_server() {
    local PACKAGE="${package_sysname}-communityserver"
    set_debconf "$PACKAGE" "$PACKAGE/ds-jwt-enabled" boolean "$DS_JWT_ENABLED"
    # The package declares the secret as a string
    set_debconf "$PACKAGE" "$PACKAGE/ds-jwt-secret" string "$DS_JWT_SECRET"
    set_debconf "$PACKAGE" "$PACKAGE/ds-jwt-secret-header" string "$DS_JWT_HEADER"
    preseed_mysql_connection "$PACKAGE"

    apt_get install -yq "$PACKAGE"
}

install_xmpp_server() {
    preseed_mysql_connection "${package_sysname}-xmppserver"
    apt_get install -yq "${package_sysname}-xmppserver"
    reconfigure_community_server
}

configure_nginx() {
    cp -f "/etc/nginx/includes/${package_sysname}-communityserver-nginx.conf.template" /etc/nginx/nginx.conf
    limit_nginx_workers

    if ! id nginx >/dev/null 2>&1; then
        systemctl stop nginx
        rm -dfr /var/log/nginx/* /var/cache/nginx/*
        useradd -s /bin/false nginx
    fi
    systemctl restart nginx
}

# Docs 10.0.5+ admits only ds and the nginx workers' group to its data dir, and its postinst saw the nginx user from before the nginx.conf swap
open_docs_data_to_nginx() {
    local DATA_DIR="/var/lib/${package_sysname}/documentserver" NGINX_USER NGINX_GROUP
    read -r NGINX_USER NGINX_GROUP _ < <(sed -n 's/^[[:space:]]*user[[:space:]]\+\([^;]*\);.*/\1/p' /etc/nginx/nginx.conf | head -n 1) || true
    NGINX_GROUP=${NGINX_GROUP:-$NGINX_USER}
    if [ -n "$NGINX_GROUP" ] && [ -d "$DATA_DIR" ] && [[ "$(stat -L -c %A "$DATA_DIR")" != *x ]] && [ "$(stat -L -c %G "$DATA_DIR")" != "$NGINX_GROUP" ]; then
        chgrp "$NGINX_GROUP" "$DATA_DIR" || warn "could not give the nginx group ${NGINX_GROUP} access to ${DATA_DIR}, Docs may answer 403"
    fi
}

print_title "INSTALL APP"

apt_get -y update

if [ "$UPDATE" = "true" ]; then
    [ "$CONTROL_PANEL_INSTALLED" != "true" ] || apt_get install -y --only-upgrade "${package_sysname}-controlpanel"
    [ "$DOCUMENT_SERVER_INSTALLED" != "true" ] || update_docs
    if [ "$COMMUNITY_SERVER_INSTALLED" = "true" ]; then
        read_community_server_connection
        migrate_mysql_accounts mysql
        update_community_server
    fi
    [ "$XMPP_SERVER_INSTALLED" != "true" ] || apt_get install -y --only-upgrade "${package_sysname}-xmppserver"
fi

[ "$INSTALLATION_TYPE" = "GROUPS" ] || [ "$DOCUMENT_SERVER_INSTALLED" != "false" ] || install_docs
[ "$CONTROL_PANEL_INSTALLED" != "false" ] || install_control_panel
[ "$COMMUNITY_SERVER_INSTALLED" != "false" ] || install_community_server
[ "$INSTALLATION_TYPE" = "GROUPS" ] || [ "$XMPP_SERVER_INSTALLED" != "false" ] || install_xmpp_server

configure_nginx
open_docs_data_to_nginx
[ "${MAKESWAP}" != "true" ] || make_swap_on_low_memory /app_swapfile

echo ""
echo "$RES_INSTALL_SUCCESS"
echo "$RES_PROPOSAL"
echo "$RES_QUESTIONS"
echo ""
