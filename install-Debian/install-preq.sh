#!/bin/bash

set -e

NODEJS_MAJOR=24

add_dotnet_repo() {
    if [ "$DIST" = "debian" ]; then
        curl -fsSL "https://packages.microsoft.com/config/${DIST}/${REV}/packages-microsoft-prod.deb" -O
        echo -e "Package: *\nPin: origin \"packages.microsoft.com\"\nPin-Priority: 1002" | tee /etc/apt/preferences.d/99microsoft-prod.pref
        dpkg --force-confnew -i packages-microsoft-prod.deb
        rm packages-microsoft-prod.deb
        return 0
    fi

    ! package_installed packages-microsoft-prod || apt_get purge -y packages-microsoft-prod
    # Ubuntu 26.04 and later ship no .NET 8 in the archive, it comes from the Ubuntu .NET backports PPA
    if [ "$DIST" = "ubuntu" ] && [ -z "$(apt-cache madison dotnet-sdk-8.0)" ]; then
        command -v add-apt-repository >/dev/null 2>&1 || apt_get install -yq software-properties-common
        add-apt-repository -y ppa:dotnet/backports
    fi
}

add_elasticsearch_repo() {
    install_repo_key https://artifacts.elastic.co/GPG-KEY-elasticsearch /usr/share/keyrings/elastic-7.x.gpg
    echo "deb [signed-by=/usr/share/keyrings/elastic-7.x.gpg] https://artifacts.elastic.co/packages/7.x/apt stable main" | tee /etc/apt/sources.list.d/elastic-7.x.list
}

add_nginx_repo() {
    # Temporary fix for missing nginx repository for debian bookworm
    local NGINX_CODENAME="${DISTRIB_CODENAME/bookworm/buster}"
    [[ ! "$DISTRIB_CODENAME" =~ ^(noble|trixie|resolute)$ ]] || return 0
    install_repo_key https://nginx.org/keys/nginx_signing.key /usr/share/keyrings/nginx.gpg
    echo "deb [signed-by=/usr/share/keyrings/nginx.gpg] https://nginx.org/packages/$DIST/ $NGINX_CODENAME nginx" | tee /etc/apt/sources.list.d/nginx.list
}

# Prints the answer that debconf has to a question, or nothing: get_debconf_answer <question>
get_debconf_answer() {
    echo "GET $1" | debconf-communicate 2>/dev/null | awk '$1 == 0 { sub(/^0 ?/, ""); print }'
}

# Finds the password of the installed MySQL; earlier installers left it only in debconf
find_installed_mysql_password() {
    start_services mysql
    find_mysql_password "$(get_debconf_answer mysql-server/root_password)" "$(get_debconf_answer "${package_sysname}-communityserver/db-pwd")" || die "${MYSQL_SERVER_USER} cannot log in to MySQL at ${MYSQL_SERVER_HOST}. Run the installer again with --update true and the login of a MySQL administrator in the environment variables MYSQL_SERVER_USER and MYSQL_SERVER_PASS. The account needs a password: Community Server connects over TCP, where auth_socket does not work"
}

# Sets the root password of the MySQL that install_dependencies installs
set_new_mysql_password() {
    MYSQL_SERVER_PASS=${MYSQL_SERVER_PASS:-"$(read_saved_mysql_password)"}
    MYSQL_SERVER_PASS=${MYSQL_SERVER_PASS:-"$(get_debconf_answer mysql-server/root_password)"}
    if [ -z "$MYSQL_SERVER_PASS" ] && [ -d /var/lib/mysql/mysql ] && [ "$COMMUNITY_SERVER_INSTALLED" != "true" ]; then
        die "/var/lib/mysql holds databases of an earlier MySQL or MariaDB. Run the installer again with the root password of that MySQL in the environment variable MYSQL_SERVER_PASS, or move this folder away to start with a new database"
    fi
    MYSQL_SERVER_PASS=${MYSQL_SERVER_PASS:-"$(random_string 12)"}
    # The package does not change the password of databases that are already there, so a wrong one must not replace the saved one
    [ ! -d /var/lib/mysql/mysql ] || return 0
    save_mysql_password
    echo "The MySQL root password is saved in ${MYSQL_PASSWORD_FILE}"
}

# Passes the MySQL settings to a package before its installation: preseed_mysql_connection <package>
preseed_mysql_connection() {
    set_debconf "$1" "$1/db-host" string "$MYSQL_SERVER_HOST"
    set_debconf "$1" "$1/db-user" string "$MYSQL_SERVER_USER"
    set_debconf "$1" "$1/db-pwd" password "$MYSQL_SERVER_PASS"
    set_debconf "$1" "$1/db-name" string "$MYSQL_SERVER_DB_NAME"
}

# Fills the MySQL settings that were not given: set_mysql_defaults [user] [database]
set_mysql_defaults() {
    MYSQL_SERVER_USER=${MYSQL_SERVER_USER:-"${1:-root}"}
    MYSQL_SERVER_DB_NAME=${MYSQL_SERVER_DB_NAME:-"${2:-$package_sysname}"}
}

# Prepares MySQL and the MYSQL_SERVER_* settings that install-app.sh passes to the packages; it reads those of an installed Community Server itself
setup_mysql() {
    local PORTAL="${package_sysname}-communityserver"
    if dependency_installed 'mysql-server*' >/dev/null || package_installed mysql-community-server; then
        upgrade_mysql_repo
        [ "$COMMUNITY_SERVER_INSTALLED" != "true" ] || return 0
        # The next apt-get install configures a Community Server that a failed run left half-configured, so it keeps its user and database
        set_mysql_defaults "$(get_debconf_answer "$PORTAL/db-user")" "$(get_debconf_answer "$PORTAL/db-name")"
        find_installed_mysql_password
        preseed_mysql_connection "$PORTAL"
        return 0
    fi

    set_mysql_defaults
    set_new_mysql_password
    add_mysql_repo
    preseed_mysql_root_password "$MYSQL_SERVER_PASS"
}

install_certbot() {
    if [ "$DIST" != "ubuntu" ]; then
        apt_get install -yq certbot
        return 0
    fi
    command -v snap >/dev/null 2>&1 || apt_get -y install snapd
    snap install --classic certbot
}

# Installs god, which watches the services of Community Server
install_god() {
    if apt_get install --dry-run ruby-god 2>/dev/null; then
        apt_get install -yq ruby-god ruby-dev
        return 0
    fi
    command -v ruby >/dev/null 2>&1 || apt_get install -yq build-essential libssl-dev libreadline-dev zlib1g-dev ruby-full
    install_god_gem
}

add_mono_repo() {
    # The official repository: Debian uses stable-buster, Ubuntu uses stable-focal
    local MONO_DISTRO="stable-buster" MONO_OPTIONS="[signed-by=/usr/share/keyrings/mono-official-stable.gpg]"
    [ "$DIST" != "ubuntu" ] || MONO_DISTRO="stable-focal"
    [ "$DISTRIB_CODENAME" != "trixie" ] || MONO_OPTIONS="[trusted=yes]"  # SHA1 key rejected by Debian 13 sqv
    echo "deb $MONO_OPTIONS https://download.mono-project.com/repo/$DIST $MONO_DISTRO/snapshots/6.8.0.123 main" | tee /etc/apt/sources.list.d/mono-official.list
    install -d -m 700 "$HOME/.gnupg"
    gpg --no-default-keyring --keyring gnupg-ring:/usr/share/keyrings/mono-official-stable.gpg --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys 3FA7E0328081BFF6A14DA29AA6A19B38D3D831EF || true
    chmod 644 /usr/share/keyrings/mono-official-stable.gpg
    # Pin mono packages to prefer mono-project repo over system mono (e.g. Debian 13 has mono 6.12)
    printf 'Package: mono-* libmono-* libmonosgen-* libmonoboehm-* ca-certificates-mono monodoc-*\nPin: origin download.mono-project.com\nPin-Priority: 1001\n' > /etc/apt/preferences.d/mono-project.pref

    # The extra repository: focal works for all supported distros
    echo "deb [signed-by=/usr/share/keyrings/mono-extra.gpg] https://d2nlctn12v279m.cloudfront.net/repo/mono/ubuntu focal main" | tee /etc/apt/sources.list.d/mono-extra.list
    install_repo_key https://d2nlctn12v279m.cloudfront.net/repo/mono/mono.key /usr/share/keyrings/mono-extra.gpg
}

install_dependencies() {
    local MONO_COMPLETE_VERSION
    apt_get update -y
    MONO_COMPLETE_VERSION=$(apt-cache madison mono-complete | grep "| 6.8.0.123" | sed -n '1p' | cut -d'|' -f2 | tr -d ' ')
    # install-app.sh configures Community Server again when the MySQL client changes
    CURRENT_MYSQL_VERSION=$(dpkg-query -W -f='${Version}' "mysql-client" || true)
    AVAILABLE_MYSQL_VERSION=$(apt-cache policy "mysql-client" | awk 'NR==3{print $2}')

    apt_get install -o DPkg::options::="--force-confnew" -yq wget \
        cron \
        mono-complete="${MONO_COMPLETE_VERSION}" \
        ca-certificates-mono \
        mono-webserver-hyperfastcgi=0.4-8 \
        nodejs \
        mysql-server \
        mysql-client \
        htop \
        nano \
        dnsutils \
        redis-server \
        apt-transport-https \
        python3-pip \
        nginx-extras \
        expect \
        dotnet-sdk-8.0

    [ "$(dpkg-query -W -f='${Version}' nodejs | cut -d. -f1)" = "$NODEJS_MAJOR" ] || die "Node.js ${NODEJS_MAJOR} was not installed, check the NodeSource repository"

    if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
        apt_get install -yq rabbitmq-server postgresql
    fi

    # Remove default-authentication-plugin from MySQL config — option removed in MySQL 8.4, causes startup failure
    find /etc/mysql -name "*.cnf" -exec sed -i '/^default-authentication-plugin/d' {} \; 2>/dev/null || true

    if apt-cache search --names-only '^ffmpeg$' | grep -q "ffmpeg"; then
        apt_get install -yq ffmpeg
    fi

    configure_redis redis-server /etc/redis/redis.conf
    start_services redis-server

    package_installed elasticsearch || apt_get install -yq elasticsearch=7.16.3
}

print_title "INSTALL PREREQUISITES"

# Before the apt-get commands below: an install configures a Community Server that a failed run left half-configured, which starts Elasticsearch
extend_elasticsearch_timeout
locale-gen en_US.UTF-8
[ "$DIST" != "ubuntu" ] || add_redis_repo
add_dotnet_repo
[ -n "$ELASTICSEARCH_REPOSITORY" ] || add_elasticsearch_repo
add_nodesource_repo "$NODEJS_MAJOR"
add_nginx_repo
set_debconf ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true
setup_mysql
install_certbot
install_god
add_mono_repo
install_dependencies
# With a password that MySQL refuses, Community Server would stay half-configured
[ "$COMMUNITY_SERVER_INSTALLED" = "true" ] || find_installed_mysql_password
exclude_from_auto_upgrades mono-complete mono-webserver-hyperfastcgi "dotnet-*" "aspnetcore-*" elasticsearch redis-server rabbitmq-server
