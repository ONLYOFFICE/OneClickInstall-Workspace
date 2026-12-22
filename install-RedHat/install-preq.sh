#!/bin/bash

set -e

cat<<EOF

#######################################
#  INSTALL PREREQUISITES
#######################################

EOF

# clean yum cache
yum clean all

yum -y install yum-utils

DIST=$( (rpm -q --whatprovides redhat-release || rpm -q --whatprovides centos-release) | sed 's/-.*//' | head -1)
REV=$(grep -oP '(?<=release )\d+' /etc/redhat-release)
MONOREV=$REV

{ yum check-update "$DIST"*-release; exitCode=$?; } || true #Checking for distribution update

UPDATE_AVAILABLE_CODE=100
if [[ $exitCode -eq $UPDATE_AVAILABLE_CODE ]]; then
	res_unsupported_version
	echo "$RES_UNSPPORTED_VERSION"
	echo "$RES_SELECT_INSTALLATION"
	echo "$RES_ERROR_REMINDER"
	echo "$RES_QUESTIONS"
	if read_continue_installation; then
		yum -y install "$DIST"*-release
	else
		exit 0;
	fi
fi

if rpm -qa | grep -E 'mariadb.*(config|[0-9]+\.[0-9]+)' | grep -v 'connector' >/dev/null 2>&1; then
   echo "$RES_MARIADB" >&2
   exit 1
fi

#Add EPEL and RPMFusion repository
yum install -y https://dl.fedoraproject.org/pub/epel/epel-release-latest-$REV.noarch.rpm || true
yum install -y https://download1.rpmfusion.org/free/el/rpmfusion-free-release-$REV.noarch.rpm || true

if [[ "$DIST" == "redhat" && "$REV" -ge 9 ]]; then
    LADSPA_PACKAGE_VERSION=$(curl -fsSL "https://mirror.stream.centos.org/9-stream/CRB/$(arch)/os/Packages/" | grep -oP 'ladspa-[0-9][^"< ]+\.rpm' | sort -V | tail -n 1)
    ${package_manager} install -y "https://mirror.stream.centos.org/9-stream/CRB/$(arch)/os/Packages/${LADSPA_PACKAGE_VERSION}"
fi

if [ "$REV" = "10" ]; then
	MONOREV="8"; REDIS_PACKAGE=valkey; FFMPEG_PACKAGE=ffmpeg-free
	YUM_EXTRA_PARAMS="--nogpgcheck --exclude=mariadb* --exclude=mysql8.4*"
elif [ "$REV" = "9" ]; then
	MONOREV="8"
	[ "$DIST" != "redhat" ] && TESTING_REPO="--enablerepo=crb" || /usr/bin/crb enable
	update-crypto-policies --set DEFAULT:SHA1
	yum -y install xorg-x11-font-utils
elif [ "$REV" = "8" ]; then
	[ "$DIST" != "redhat" ] && POWERTOOLS_REPO="--enablerepo=powertools" || /usr/bin/crb enable
fi
[ "$REV" = "10" ] || [ "$REV" = "9" ] && hyperfastcgi_version=${hyperfastcgi_version:-"0.4-8"}
[ "$REV" = "8" ] && hyperfastcgi_version=${hyperfastcgi_version:-"0.4-7"}
REDIS_PACKAGE="${REDIS_PACKAGE:-redis}"

#add dotnet repo
if [ "$REV" = "7" ] || [[ $DIST != "redhat" && $REV = "8" ]]; then
	rpm -Uvh https://packages.microsoft.com/config/centos/$REV/packages-microsoft-prod.rpm || true
elif rpm -q packages-microsoft-prod; then
	yum remove -y packages-microsoft-prod dotnet*
fi

#add hyperfastcgi repo
cat > /etc/yum.repos.d/mono-extra.repo <<END
[mono-extra]
name=mono-extra repo
baseurl=https://d2nlctn12v279m.cloudfront.net/repo/mono/centos$MONOREV/main/noarch/
gpgcheck=1
gpgkey=https://d2nlctn12v279m.cloudfront.net/repo/mono/mono.key
enabled=1
END
[[ $hyperfastcgi_version = "0.4-8" ]] && sed -i "s/centos8/centos9/g" /etc/yum.repos.d/mono-extra.repo

#add mysql repo
[ "$REV" != "7" ] && dnf remove -y @mysql && dnf module -y reset mysql && dnf module -y disable mysql
MYSQL_REPO_VERSION="$(curl -fsSL https://repo.mysql.com | grep -oP "mysql84-community-release-el${REV}-\K.*" | grep -o '^[^.]*' | sort -n | tail -n1)"
yum localinstall -y https://repo.mysql.com/mysql84-community-release-el${REV}-${MYSQL_REPO_VERSION}.noarch.rpm || true

# Oracle promoted MySQL 9.7 to LTS and disabled 8.4 by default in this release package; pin back to 8.4 to avoid an unplanned major-version upgrade
yum-config-manager --disable 'mysql-*-lts-community' 'mysql-innovation-community' 'mysql-tools-innovation-community' 'mysql-cluster-innovation-community' &>/dev/null || true
yum-config-manager --enable mysql-8.4-lts-community mysql-tools-8.4-lts-community &>/dev/null || true

#add mono repo
MONO_KEY_FINGERPRINT="3FA7E0328081BFF6A14DA29AA6A19B38D3D831EF"
MONO_KEY_PATH="/etc/pki/rpm-gpg/RPM-GPG-KEY-mono"
{ save_pinned_key "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${MONO_KEY_FINGERPRINT}" "${MONO_KEY_FINGERPRINT}" "${MONO_KEY_PATH}" && rpm --import "${MONO_KEY_PATH}"; } || true
curl -fsSL https://download.mono-project.com/repo/centos$MONOREV-stable.repo | tee /etc/yum.repos.d/mono-centos$MONOREV-stable.repo

# mono-complete's libgdiplus0 needs libtiff.so.5, dropped from CentOS 10 with no upstream compat package; vendor it from CentOS Stream 9
if [ "$REV" = "10" ] && ! rpm -q --whatprovides 'libtiff.so.5()(64bit)' &>/dev/null; then
	COMPAT_DIR=$(mktemp -d); mkdir -p "$COMPAT_DIR/root"
	LIBTIFF_EL9_RPM=$(curl -fsSL "https://mirror.stream.centos.org/9-stream/AppStream/$(arch)/os/Packages/" | grep -oP "libtiff-[0-9][^\"< ]+\.$(arch)\.rpm" | sort -V | tail -n 1)

	yum -y install rpm-build
	curl -fsSL -o "$COMPAT_DIR/libtiff.rpm" "https://mirror.stream.centos.org/9-stream/AppStream/$(arch)/os/Packages/${LIBTIFF_EL9_RPM}"
	(cd "$COMPAT_DIR/root" && rpm2cpio "$COMPAT_DIR/libtiff.rpm" | cpio -idm --quiet './usr/lib64/libtiff.so.5*')

	printf '%s\n' "Name: compat-libtiff5" "Version: 1" "Release: 1" "Summary: Provides libtiff.so.5 for mono-complete on EL10" \
		"License: BSD" "BuildArch: $(arch)" "AutoReq: no" "Provides: libtiff.so.5()(64bit)" \
		"%description" "%files" "/usr/lib64/libtiff.so.5*" \
		> "$COMPAT_DIR/compat-libtiff5.spec"

	rpmbuild -bb --define "_topdir $COMPAT_DIR/rpmbuild" --buildroot "$COMPAT_DIR/root" "$COMPAT_DIR/compat-libtiff5.spec"
	yum -y install "$COMPAT_DIR/rpmbuild/RPMS/$(arch)/compat-libtiff5-1-1.$(arch).rpm"
	rm -rf "$COMPAT_DIR"
fi

# add elasticsearch repo
if [ -z "$ELASTICSEARCH_REPOSITORY" ]; then
    rpm --import https://artifacts.elastic.co/GPG-KEY-elasticsearch
    {   echo "[elasticsearch]"
        echo "name=Elasticsearch repository for 7.x packages"
        echo "baseurl=https://artifacts.elastic.co/packages/7.x/yum"
        echo "gpgcheck=1"
        echo "gpgkey=https://artifacts.elastic.co/GPG-KEY-elasticsearch"
        echo "enabled=1"
        echo "autorefresh=1"
        echo "type=rpm-md"
    } > /etc/yum.repos.d/elasticsearch.repo
fi

# add nginx repo
cat > /etc/yum.repos.d/nginx.repo <<END
[nginx-stable]
name=nginx stable repo
baseurl=https://nginx.org/packages/centos/$REV/\$basearch/
gpgcheck=1
enabled=1
gpgkey=https://nginx.org/keys/nginx_signing.key
module_hotfixes=true
END

# add nodejs repo
NODEJS_MAJOR=24
curl -fsSL https://rpm.nodesource.com/setup_${NODEJS_MAJOR}.x | sed '/update -y\|sleep/d' | bash - || true

# Distro Node.js and npm conflict with the NodeSource packages, so replace them without removing the packages that depend on nodejs
if [ -f /etc/yum.repos.d/nodesource-nodejs.repo ] && rpm -q nodejs >/dev/null 2>&1 && [ "$(rpm -q --qf '%{VERSION}' nodejs | cut -d. -f1)" != "${NODEJS_MAJOR}" ]; then
	rpm -e --nodeps $(rpm -qa --qf '%{NAME}\n' | grep -xE 'nodejs|npm|nodejs-npm|nodejs-docs|nodejs-libs|nodejs-full-i18n')
fi

if ! rpm -q mysql-community-server; then
	MYSQL_FIRST_TIME_INSTALL="true";
elif [ "$UPDATE" = "true" ]; then
	rpm --import https://repo.mysql.com/RPM-GPG-KEY-mysql-2022
fi

yum -y install python3-dnf-plugin-versionlock || yum -y install yum-plugin-versionlock
yum versionlock clear

yum -y install epel-release \
			python3 \
			python3-pip \
			nano \
			htop \
			${REDIS_PACKAGE} \
			${FFMPEG_PACKAGE:-ffmpeg} \
			mysql-community-server \
			mysql-community-client \
			mono-webserver-hyperfastcgi-$hyperfastcgi_version \
			mono-complete-6.8.0.123-0.xamarin.2.epel$MONOREV \
			jq \
			redhat-rpm-config \
			ruby-devel \
			gcc \
			make \
			SDL2 $POWERTOOLS_REPO \
			nodejs $NODEJS_OPTION \
			dotnet-sdk-8.0 \
			${YUM_EXTRA_PARAMS} ${TESTING_REPO}
			
# These packages can upgrade OpenSSL past the installed OpenSSH; repair it now so a failure below does not leave the host without SSH
repair_openssh_after_openssl_upgrade

[ "$(rpm -q --qf '%{VERSION}' nodejs | cut -d. -f1)" = "${NODEJS_MAJOR}" ] || { echo "Node.js ${NODEJS_MAJOR} was not installed, check the NodeSource repository"; exit 1; }

yum versionlock mono-complete
rpm -q elasticsearch || yum install -y elasticsearch-7.16.3-1

command -v god &>/dev/null || gem install --bindir /usr/bin "$(ruby -e 'puts RUBY_VERSION > "3" ? "resurrected_god" : "god"')" --no-document

# Remove default-authentication-plugin from MySQL config — option removed in MySQL 8.4, causes startup failure
sed -i '/^default-authentication-plugin/d' /etc/my.cnf /etc/my.cnf.d/*.cnf 2>/dev/null || true

if ! command -v certbot &>/dev/null; then
  if yum list available certbot &>/dev/null; then
    yum install -y certbot
  else
    yum install -y snapd
    ln -fs /var/lib/snapd/snap /snap; systemctl start --now snapd.socket; snap wait system seed.loaded
    snap install --classic certbot; ln -s /snap/bin/certbot /usr/bin/certbot
  fi
fi
			
if ! command -v semanage &> /dev/null; then
	yum install -y policycoreutils-python || yum install -y policycoreutils-python-utils
fi 
semanage permissive -a httpd_t

package_services="${REDIS_PACKAGE} mysqld elasticsearch"

if [ "$INSTALLATION_TYPE" = "WORKSPACE_ENTERPRISE" ]; then
	{ yum check-update postgresql; PSQLExitCode=$?; } || true

	#add rabbitmq & erlang repo; the RabbitMQ mirrors have no el/10 build yet, el/9 packages install fine on el10
	RABBITMQ_DIST=$REV; [ "$REV" = "10" ] && RABBITMQ_DIST="9"
	add_rabbitmq_repo "$RABBITMQ_DIST" || exit 1
	add_erlang_repo "$RABBITMQ_DIST" || exit 1

	if rpm -q rabbitmq-server; then
		if [ "$(yum list installed rabbitmq-server | awk '/rabbitmq-server/ {gsub(/@/, "", $NF); print $NF}')" != "$(repoquery rabbitmq-server --qf='%{repoid}' | tail -n 1)" ]; then
			res_rabbitmq_update
			echo "$RES_RABBITMQ_VERSION"
			echo "$RES_RABBITMQ_REMINDER"
			echo "$RES_RABBITMQ_INSTALLATION"
			if read_continue_installation; then
				# Stop the broker before wiping its data: a running node writes to mnesia on shutdown, and the files next to the node directory must go too
				systemctl stop rabbitmq-server || true
				yum -y remove rabbitmq-server 'erlang*'
				rm -rf /var/lib/rabbitmq/mnesia
				[ -f "/etc/yum.repos.d/rabbitmq-server.repo" ] && rm -f /etc/yum.repos.d/rabbitmq-server.repo || true
			else
				rm -f /etc/yum.repos.d/rabbitmq_*
			fi
		fi
	fi

	enable_rabbitmq_feature_flags
	yum -y install rabbitmq-server postgresql postgresql-server
	if [[ $PSQLExitCode -eq $UPDATE_AVAILABLE_CODE ]]; then
		yum -y install postgresql-upgrade
		postgresql-setup --upgrade || true
	fi
	postgresql-setup --initdb || true

	sed -E -i "s/(host\s+(all|replication)\s+all\s+(127\.0\.0\.1\/32|\:\:1\/128)\s+)(ident|trust|md5)/\1scram-sha-256/" /var/lib/pgsql/data/pg_hba.conf
	sed -i "s/^#\?password_encryption = .*/password_encryption = 'scram-sha-256'/" /var/lib/pgsql/data/postgresql.conf

	package_services+=" rabbitmq-server postgresql"
fi
