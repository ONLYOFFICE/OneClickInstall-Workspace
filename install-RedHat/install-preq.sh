#!/bin/bash

set -e

NODEJS_MAJOR=24

# Offers to install a pending release of the distribution
check_distribution_update() {
    local UPDATE_CODE=0
    yum check-update "$DIST"*-release || UPDATE_CODE=$?
    # Exit code 100 means that an update is pending
    [ "$UPDATE_CODE" -eq 100 ] || return 0
    echo "You have an unsupported version of $DIST installed"
    echo "Select 'N' to cancel the ONLYOFFICE installation (recommended). Select 'Y' to continue installing ONLYOFFICE"
    echo "Please note, that if you continue with the installation, there may be errors"
    echo "$RES_QUESTIONS"
    ask_yes_no "Continue installation" || exit 0
    yum -y install "$DIST"*-release
}

add_epel_repos() {
    yum install -y "https://dl.fedoraproject.org/pub/epel/epel-release-latest-$REV.noarch.rpm" || true
    yum install -y "https://download1.rpmfusion.org/free/el/rpmfusion-free-release-$REV.noarch.rpm" || true
}

# Prints the URL of the latest build of a package in CentOS Stream 9: stream9_package_url <repository> <package>
stream9_package_url() {
    local PACKAGES_URL PACKAGE_FILE
    PACKAGES_URL="https://mirror.stream.centos.org/9-stream/$1/$(arch)/os/Packages"
    PACKAGE_FILE=$(curl -fsSL "$PACKAGES_URL/" | grep -oP "$2-[0-9][^\"< ]+\.$(arch)\.rpm" | sort -V | tail -n 1)
    echo "$PACKAGES_URL/$PACKAGE_FILE"
}

# Prepares the host for its EL release (builder repository, crypto policy) and sets the package names and yum options; install-app.sh uses REDIS_PACKAGE too
prepare_el_release() {
    REDIS_PACKAGE=redis
    FFMPEG_PACKAGE=ffmpeg
    # hyperfastcgi 0.4-8 is built for EL9
    HYPERFASTCGI_VERSION=0.4-8
    MONO_EXTRA_RELEASE=9
    YUM_OPTIONS=()
    case "$REV" in
        8 )
            HYPERFASTCGI_VERSION=0.4-7
            MONO_EXTRA_RELEASE=8
            enable_builder_repo powertools
        ;;
        9 )
            enable_builder_repo crb
            update-crypto-policies --set DEFAULT:SHA1
            yum -y install xorg-x11-font-utils
        ;;
        10 )
            REDIS_PACKAGE=valkey
            FFMPEG_PACKAGE=ffmpeg-free
            # EL10 refuses the SHA-1 signatures of the Mono packages, and its own MariaDB and MySQL conflict with the MySQL packages
            YUM_OPTIONS=(--setopt=mono-centos8-stable.gpgcheck=0 --setopt=mono-extra.gpgcheck=0 "--exclude=mariadb*" "--exclude=mysql8.4*")
        ;;
    esac
}

# Enables the repository with the build dependencies, which RHEL has only as a subscription repository: enable_builder_repo <repository>
enable_builder_repo() {
    if [ "$DIST" = "redhat" ]; then
        /usr/bin/crb enable
    else
        YUM_OPTIONS+=("--enablerepo=$1")
    fi
}

add_dotnet_repo() {
    if [ "$REV" = "8" ] && [ "$DIST" != "redhat" ]; then
        rpm -Uvh "https://packages.microsoft.com/config/centos/$REV/packages-microsoft-prod.rpm" || true
    elif package_installed packages-microsoft-prod; then
        yum remove -y packages-microsoft-prod 'dotnet*'
    fi
}

add_mysql_repo() {
    local REPO_PACKAGE="mysql84-community-release-el${REV}" REPO_PACKAGE_VERSION
    # The MySQL module of the distribution hides the packages of the repository; a host without modules has nothing to disable
    { dnf remove -y @mysql && dnf module -y reset mysql && dnf module -y disable mysql; } || true
    REPO_PACKAGE_VERSION="$(curl -fsSL https://repo.mysql.com | grep -oP "${REPO_PACKAGE}-\K.*" | grep -o '^[^.]*' | sort -n | tail -n1)"
    yum localinstall -y "https://repo.mysql.com/${REPO_PACKAGE}-${REPO_PACKAGE_VERSION}.noarch.rpm" || true

    # Oracle promoted MySQL 9.7 to LTS and disabled 8.4 by default in this release package; pin back to 8.4 to avoid an unplanned major-version upgrade
    yum-config-manager --disable 'mysql-*-lts-community' 'mysql-innovation-community' 'mysql-tools-innovation-community' 'mysql-cluster-innovation-community' &>/dev/null || true
    yum-config-manager --enable mysql-8.4-lts-community mysql-tools-8.4-lts-community &>/dev/null || true
}

add_mono_repos() {
    # The key check of the weekly pin report looks for the fingerprint in this URL
    local KEY_URL="https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x3FA7E0328081BFF6A14DA29AA6A19B38D3D831EF" KEY_PATH="/etc/pki/rpm-gpg/RPM-GPG-KEY-mono"
    cat > /etc/yum.repos.d/mono-extra.repo <<END
[mono-extra]
name=mono-extra repo
baseurl=https://d2nlctn12v279m.cloudfront.net/repo/mono/centos$MONO_EXTRA_RELEASE/main/noarch/
gpgcheck=1
gpgkey=https://d2nlctn12v279m.cloudfront.net/repo/mono/mono.key
enabled=1
END
    { save_pinned_key "$KEY_URL" "${KEY_URL##*0x}" "$KEY_PATH" && rpm --import "$KEY_PATH"; } || true
    # The Mono packages for EL8 are the latest
    curl -fsSL https://download.mono-project.com/repo/centos8-stable.repo | tee /etc/yum.repos.d/mono-centos8-stable.repo
}

# mono-complete's libgdiplus0 needs libtiff.so.5, dropped from CentOS 10 with no upstream compat package; vendor it from CentOS Stream 9
install_compat_libtiff() {
    local COMPAT_DIR
    ! rpm -q --whatprovides 'libtiff.so.5()(64bit)' &>/dev/null || return 0

    COMPAT_DIR=$(mktemp -d)
    mkdir -p "$COMPAT_DIR/root"

    yum -y install rpm-build
    curl -fsSL -o "$COMPAT_DIR/libtiff.rpm" "$(stream9_package_url AppStream libtiff)"
    (cd "$COMPAT_DIR/root" && rpm2cpio "$COMPAT_DIR/libtiff.rpm" | cpio -idm --quiet './usr/lib64/libtiff.so.5*')

    printf '%s\n' "Name: compat-libtiff5" "Version: 1" "Release: 1" "Summary: Provides libtiff.so.5 for mono-complete on EL10" \
        "License: BSD" "BuildArch: $(arch)" "AutoReq: no" "Provides: libtiff.so.5()(64bit)" \
        "%description" "%files" "/usr/lib64/libtiff.so.5*" \
        > "$COMPAT_DIR/compat-libtiff5.spec"

    rpmbuild -bb --define "_topdir $COMPAT_DIR/rpmbuild" --buildroot "$COMPAT_DIR/root" "$COMPAT_DIR/compat-libtiff5.spec"
    yum -y install "$COMPAT_DIR/rpmbuild/RPMS/$(arch)/compat-libtiff5-1-1.$(arch).rpm"
    rm -rf "$COMPAT_DIR"
}

add_elasticsearch_repo() {
    rpm --import https://artifacts.elastic.co/GPG-KEY-elasticsearch
    cat > /etc/yum.repos.d/elasticsearch.repo <<END
[elasticsearch]
name=Elasticsearch repository for 7.x packages
baseurl=https://artifacts.elastic.co/packages/7.x/yum
gpgcheck=1
gpgkey=https://artifacts.elastic.co/GPG-KEY-elasticsearch
enabled=1
autorefresh=1
type=rpm-md
END
}

add_nginx_repo() {
    cat > /etc/yum.repos.d/nginx.repo <<END
[nginx-stable]
name=nginx stable repo
baseurl=https://nginx.org/packages/centos/$REV/\$basearch/
gpgcheck=1
enabled=1
gpgkey=https://nginx.org/keys/nginx_signing.key
module_hotfixes=true
END
}

add_nodejs_repo() {
    # The script would also update the host and pause between its steps
    curl -fsSL "https://rpm.nodesource.com/setup_${NODEJS_MAJOR}.x" | sed '/update -y\|sleep/d' | bash - || true

    # Distro Node.js and npm conflict with the NodeSource packages, so replace them without removing the packages that depend on nodejs
    if [ -f /etc/yum.repos.d/nodesource-nodejs.repo ] && package_installed nodejs && [ "$(rpm -q --qf '%{VERSION}' nodejs | cut -d. -f1)" != "$NODEJS_MAJOR" ]; then
        rpm -e --nodeps $(rpm -qa --qf '%{NAME}\n' | grep -xE 'nodejs|npm|nodejs-npm|nodejs-docs|nodejs-libs|nodejs-full-i18n')
    fi
}

install_dependencies() {
    yum -y install python3-dnf-plugin-versionlock
    yum versionlock clear

    yum -y install epel-release \
        python3 \
        python3-pip \
        nano \
        htop \
        "$REDIS_PACKAGE" \
        "$FFMPEG_PACKAGE" \
        mysql-community-server \
        mysql-community-client \
        "mono-webserver-hyperfastcgi-$HYPERFASTCGI_VERSION" \
        mono-complete-6.8.0.123-0.xamarin.2.epel8 \
        jq \
        redhat-rpm-config \
        ruby-devel \
        gcc \
        make \
        SDL2 \
        nodejs \
        dotnet-sdk-8.0 \
        "${YUM_OPTIONS[@]}"

    # These packages can upgrade OpenSSL past the installed OpenSSH; repair it now so a failure below does not leave the host without SSH
    repair_openssh_after_openssl_upgrade

    [ "$(rpm -q --qf '%{VERSION}' nodejs | cut -d. -f1)" = "$NODEJS_MAJOR" ] || die "Node.js ${NODEJS_MAJOR} was not installed, check the NodeSource repository"

    yum versionlock mono-complete
    package_installed elasticsearch || yum install -y elasticsearch-7.16.3-1
    install_god_gem

    # Remove default-authentication-plugin from MySQL config — option removed in MySQL 8.4, causes startup failure
    sed -i '/^default-authentication-plugin/d' /etc/my.cnf /etc/my.cnf.d/*.cnf 2>/dev/null || true
}

install_certbot() {
    ! command -v certbot &>/dev/null || return 0
    if yum list available certbot &>/dev/null; then
        yum install -y certbot
        return 0
    fi
    yum install -y snapd
    ln -fs /var/lib/snapd/snap /snap
    systemctl start --now snapd.socket
    snap wait system seed.loaded
    snap install --classic certbot
    ln -s /snap/bin/certbot /usr/bin/certbot
}

print_title "INSTALL PREREQUISITES"

yum clean all
yum -y install yum-utils

DIST=$( (rpm -q --whatprovides redhat-release || rpm -q --whatprovides centos-release) | sed 's/-.*//' | head -1)
REV=$(grep -oP '(?<=release )\d+' /etc/redhat-release)

check_distribution_update
! rpm -qa | grep -E 'mariadb.*(config|[0-9]+\.[0-9]+)' | grep -qv 'connector' || die "to continue the installation, you need to remove MariaDB"

add_epel_repos
# ffmpeg needs ladspa, which RHEL does not have
[ "$DIST" != "redhat" ] || [ "$REV" -lt 9 ] || yum install -y "$(stream9_package_url CRB ladspa)"
prepare_el_release
add_dotnet_repo
add_mysql_repo
add_mono_repos
[ "$REV" != "10" ] || install_compat_libtiff
[ -n "$ELASTICSEARCH_REPOSITORY" ] || add_elasticsearch_repo
add_nginx_repo
add_nodejs_repo

# install-app.sh sets the root password of a new MySQL
if ! package_installed mysql-community-server; then
    MYSQL_FIRST_TIME_INSTALL="true"
elif [ "$UPDATE" = "true" ]; then
    rpm --import https://repo.mysql.com/RPM-GPG-KEY-mysql-2022
fi

install_dependencies
install_certbot
command -v semanage &>/dev/null || yum install -y policycoreutils-python-utils
semanage permissive -a httpd_t

if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
    add_rabbitmq_repo "$REV" || exit 1
    setup_erlang "$REV"
    replace_old_rabbitmq
    enable_rabbitmq_feature_flags
    yum -y install rabbitmq-server
    install_postgresql
fi
