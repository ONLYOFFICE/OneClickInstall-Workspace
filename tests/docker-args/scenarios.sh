#!/bin/bash
# Scenarios of tests/docker-args/check.sh for ONLYOFFICE Workspace

# Without versions the installer would ask the registry
OLD_VERSIONS=(-cv 12.8.0.1971 -dv 10.0.0 -cpv 3.5.5.549 -mv 1.6.75)
NEW_VERSIONS=(-cv 12.9.2.2000 -dv 10.0.5 -cpv 3.6.2.554 -mv 1.6.76)
HOST_OPTIONS=(-skiphc true -skipdc true -ms false -noni true)

# Stops all the containers of the scenario
stop_containers() {
    local CONTAINER
    [ "$SKIP_SCENARIO" = "false" ] || return 0
    for CONTAINER in "$STATE"/containers/*; do FAKE_DOCKER_STATE="$STATE" "$FAKE_BIN/docker" stop "${CONTAINER##*/}" > /dev/null; done
}

# Makes the installed Mail Server one that has the database in its own container, Community Server knows this address
forget_mail_database_server() {
    [ "$SKIP_SCENARIO" = "false" ] || return 0
    sed -i '/^MYSQL_/d' "$STATE/containers/onlyoffice-mail-server/env"
    sed -i 's/^MAIL_SERVER_DB_HOST=.*/MAIL_SERVER_DB_HOST=onlyoffice-mail-server/' "$STATE/containers/onlyoffice-community-server/env"
}

# Adds the users of the created database to the result of the scenario
record_mysql_users() {
    [ "$SKIP_SCENARIO" = "true" ] || { sed 's/^/setup.sql: /' "$STATE/app/mysql/initdb/setup.sql"; echo; } >> "$ACTUAL"
}

scenario enterprise-with-mail
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -md example.com
record_mysql_users
FAKE_DATE="2026-02-02T00:00:00"
# The update keeps the secrets, the passwords and the date of the first installation
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# The update of a portal with stopped containers keeps the port of Community Server and the Mail Server that is not outdated
scenario stopped-portal
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -md example.com -cp 8080
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# The new container of Community Server does not start: it gets the default branding of the old one all the same
scenario failed-start-of-update
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -ims false -icp false
FAKE_DOCKER_FAIL_RUN="onlyoffice-community-server"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ims false -icp false

# The default branding cannot be copied, for example without free space: the update goes on with a warning
scenario failed-copy
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -ims false -icp false
[ "$SKIP_SCENARIO" = "true" ] || touch "$STATE/containers/onlyoffice-community-server/copy-fails"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ims false -icp false

# Community Server that could not start on a taken port gets another one
scenario stopped-portal-new-port
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -ims false -icp false
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -cp 8080

# Mail Server of old versions has the database in its own container, so an update replaces it even with the same version and copies the database to MySQL
scenario old-mail-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -md example.com
forget_mail_database_server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# The container with the only copy of the mail database stays when the database cannot be copied, and Community Server stays as it was; a stopped container starts for the copy. The next update makes the copy again, and Community Server that it leaves out gets the new address from the one after it
scenario failed-mail-database-copy
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -icp false -ies false -md example.com
forget_mail_database_server
[ "$SKIP_SCENARIO" = "true" ] || touch "$STATE/containers/onlyoffice-mail-server/dump-fails"
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ids false -icp false -ies false
[ "$SKIP_SCENARIO" = "true" ] || rm "$STATE/containers/onlyoffice-mail-server/dump-fails"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ids false -icp false -ies false -ics false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ids false -icp false -ies false

# Control Panel of a portal with an external database installs Mail Server with its own one, the update cannot copy it there and leaves this container; its database starts together with it
scenario own-mail-database
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -ids false -icp false -ies false -md example.com -mysqlh db.example.com
forget_mail_database_server
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -u true -ids false -icp false -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ids false -icp false -ies false

# Community Server is created again to know the added component
scenario added-component
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false
# Nobody asks for an update, so the new container of Community Server has the installed version
run_installer "${HOST_OPTIONS[@]}" -dv 10.0.5 -cpv 3.6.2.554 -ims false

# Mail Server alone does not tell the password of the Community Server user, it comes from setup.sql
scenario added-community-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ics false -ids false -icp false -ies false -md example.com
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -icp false -ims false -ies false

# Community Server of old versions had the database in its own container, the update moves it out with the former passwords
scenario moved-database
[ "$SKIP_SCENARIO" = "true" ] || { mkdir -p "$STATE/app/CommunityServer/mysql"; touch "$STATE/app/CommunityServer/mysql/ibdata1"; }
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ims false -icp false -ids false -ies false
# A new installation does not use the files that are left there, so its database gets random passwords
[ "$SKIP_SCENARIO" = "true" ] || rm -r "$STATE/containers" "$STATE/app/mysql"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false -ids false -ies false

# The files of a database, on another disk, without its containers and setup.sql: only the former default passwords can fit
scenario old-database
[ "$SKIP_SCENARIO" = "true" ] || { mkdir -p "$STATE/disk" "$STATE/app/mysql"; touch "$STATE/disk/ibdata1"; ln -s "$STATE/disk" "$STATE/app/mysql/data"; }
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false -ids false -ies false
# The database container of a compose file keeps its files in a volume, not in the folder of the installer
[ "$SKIP_SCENARIO" = "true" ] || rm -r "$STATE/containers/onlyoffice-community-server" "$STATE/app/mysql/data/ibdata1" "$STATE/app/mysql/initdb/setup.sql"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false -ids false -ies false
# The passwords of this database do not reach one on another host
[ "$SKIP_SCENARIO" = "true" ] || rm -r "$STATE/containers/onlyoffice-mysql-server"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -mysqlh db.example.com -ims false -icp false -ids false

scenario workspace-without-mail
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -it workspace -ims false -cp 8080

scenario groups
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -it groups

# The MySQL container keeps its own port, the given one is only for MySQL on another host
scenario all-credentials
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -mysqlprt 3307 -md example.com -mk given-key -js "given secret" -jh CustomHeader -un user -p password \
    -mysqld portal -mysqlu portal_user -mysqlp 'pa$$ word=' -mysqlrp 'root=password' -mysqlmd mail -mysqlmu mail_user -mysqlmp mail_password
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -skipvc true

scenario external-components
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -mysqlh db.example.com -mysqlprt 3307 -esh search.example.com -esp 9201 \
    -ids false -dip docs.example.com -ims false -mip mail.example.com -mdbip maildb.example.com
# The update asks for none of them, so it takes their addresses and the port of MySQL from Community Server and installs no Docs here
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -cpv 3.6.2.555
# The command line moves the portal to other Docs
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2002 -cpv 3.6.2.556 -dip other.example.com
# An image that is asked for is still downloaded
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ids pull -ics false -icp false

scenario external-components-with-secrets
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -dip docs.example.com -js "secret of Docs" -ims false -mip mail.example.com -mysqlmp mail_password -icp false -ies false
# Community Server of old versions has no JWT settings, the update warns that the Docs do not know its new secret
[ "$SKIP_SCENARIO" = "true" ] || sed -i '/^DOCUMENT_SERVER_JWT_/d' "$STATE/containers/onlyoffice-community-server/env"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -icp false -ies false

# An installation that adds a component to a stopped portal keeps the external hosts and the settings of their databases, also when it names the same hosts again
scenario added-to-external-components
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -mysqlh db.example.com -mysqlprt 3307 -mysqld portal -mysqlu portal_user -mysqlp user_password -mysqlrp root_password -esh search.example.com -esp 9201 \
    -ids false -dip docs.example.com -js "secret of Docs" -ims false -mip mail.example.com -mdbip maildb.example.com -mysqlmp mail_password -icp false
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -mysqlh db.example.com -esh search.example.com -dip docs.example.com
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -md example.com -mysqlru admin -mysqlmd mail
[ "$SKIP_SCENARIO" = "true" ] || rm -r "$STATE/containers/onlyoffice-control-panel"
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false

# An update with the same version creates Community Server again for another address of Docs or Mail Server, the name of the Docs container moves the portal to Docs of this host
scenario moved-by-address
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -dip docs.example.com -js "secret of Docs" -ims false -mip mail.example.com -md example.com -mysqlmp mail_password -icp false -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -dip other.example.com
# So do the new settings of the same Docs or Mail Server, the ones that it already has change nothing
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -js "secret of other Docs"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -mysqlmp other_password
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -js "secret of other Docs" -dip other.example.com -mysqlmp other_password -mip mail.example.com -md example.com
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -mip other-mail.example.com
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -ies false -dip onlyoffice-document-server

# The portal reaches the Docs of this host by an outside address and Mail Server by the address of its container: the update goes on updating both
scenario local-components-by-address
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -dip 192.0.2.10 -md example.com -ies false
[ "$SKIP_SCENARIO" = "true" ] || sed -i 's/^MAIL_SERVER_API_HOST=.*/MAIL_SERVER_API_HOST=172.18.0.5/' "$STATE/containers/onlyoffice-community-server/env"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ies false
# Both containers get a new secret with the same versions too, and both keep the installed one when only one of them is updated
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ies false -js "new secret"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ies false -ids false -js "secret without Docs"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ies false -ics false -js "secret without portal"

# Control Panel has replaced the external Docs with a container on this host, Community Server still has their address: the update stays with the container
scenario docs-from-control-panel
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -dip docs.example.com -js "secret of Docs" -ims false -ies false
[ "$SKIP_SCENARIO" = "true" ] || { FAKE_DOCKER_STATE="$STATE" "$FAKE_BIN/docker" pull onlyoffice/documentserver-ee:10.0.5; FAKE_DOCKER_STATE="$STATE" "$FAKE_BIN/docker" run -d --name onlyoffice-document-server -e "JWT_SECRET=secret of Docs" onlyoffice/documentserver-ee:10.0.5; } > /dev/null
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -ies false -dip docs.example.com

# The Docs container of the portal stays with its old secret after the move, the next update takes the one of the new Docs from Community Server
scenario moved-to-external-docs
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -js "old secret" -ims false -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -dip docs.example.com -js "secret of Docs" -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2002 -ies false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2002 -ies false -js "new secret of Docs"
# The unused container of this host has the secret of the external Docs now
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2002 -ies false -ids false -dip docs.example.com -js "last secret of Docs"
# An update without Community Server changes only the container of this host
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ies false -ics false -js "secret of the unused Docs"

# The installed Community Server knows the database of the Mail Server on another host
scenario recreated-community-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -icp false -ims false -ies false -mip mail.example.com -mdbip database.example.com -mysqlmp mail_password -mysqlmd mail -mysqlmu mail_user -mysqlrp root_password -mysqlp user_password
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.9.2.2001 -u true -ids false -icp false -ims false -ies false -mip mail.example.com
# The password of one database does not reach another one, of the same Mail Server or not
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.9.2.2002 -u true -ids false -icp false -ims false -ies false -mip mail.example.com -mdbip moved.example.com
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.9.2.2003 -u true -ids false -icp false -ims false -ies false -mip mail.example.com -mdbip moved.example.com -mysqlmp mail_password
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.9.2.2004 -u true -ids false -icp false -ims false -ies false -mip other.example.com

# One next to a Mail Server here has only the root password of MySQL, which the Mail Server on another host must not get
scenario moved-mail-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ids false -icp false -ies false -md example.com
[ "$SKIP_SCENARIO" = "true" ] || rm -r "$STATE/containers/onlyoffice-mail-server"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.9.2.2001 -u true -ids false -icp false -ies false -mip mail.example.com

# The update opens nothing that the administrator has bound to one address or closed
scenario ports-on-one-address
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false -ies false
[ "$SKIP_SCENARIO" = "true" ] || { sed -i 's/^/127.0.0.1:/' "$STATE/containers/onlyoffice-community-server/ports"; echo "127.0.0.1:8080:80" > "$STATE/containers/onlyoffice-document-server/ports"; }
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2001 -dv 10.0.6 -icp false -ies false
[ "$SKIP_SCENARIO" = "true" ] || echo "127.0.0.1:80:80" > "$STATE/containers/onlyoffice-community-server/ports"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2002 -dv 10.0.6 -icp false -ies false
# One on the network of the host has no port bindings
[ "$SKIP_SCENARIO" = "true" ] || : > "$STATE/containers/onlyoffice-community-server/ports"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -cv 12.9.2.2003 -dv 10.0.6 -icp false -ies false

# The update keeps the open ports without -es true; nobody has asked for Elasticsearch, so its port stays closed
scenario docs-as-external-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ics false -ims false -icp false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -dv 10.0.6 -esv 7.17.0 -ics false -ims false -icp false

scenario mail-as-external-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ics false -ids false -icp false -ies false -md example.com -mysqlmu mail_user
record_mysql_users
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -mv 1.6.77 -ics false -ids false -icp false -ies false

scenario elasticsearch-as-external-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ies true -ics false -ids false -ims false -icp false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -esv 7.17.0 -ics false -ids false -ims false -icp false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -es false -ics false -ids false -ims false -icp false

# Earlier releases opened such servers, an update that replaces nothing still warns about them
scenario open-servers-without-protection
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ies true -je false -mysqlmp Isadmin123 -md example.com -ics false -icp false
[ "$SKIP_SCENARIO" = "true" ] || printf '127.0.0.1:9200:9200\n192.0.2.10:9200:9200\n' > "$STATE/containers/onlyoffice-elasticsearch/ports"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -ics false -icp false

scenario pull-only
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ics pull -ids pull -ims pull -icp pull -ies pull -md example.com

scenario failed-start
FAKE_DOCKER_FAIL_RUN="onlyoffice-elasticsearch"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false

# Docker before 23.0 cannot unpack the Docs images since 10.1: without the permission to update Docker the installer stops before it touches a container
scenario old-docker
FAKE_DOCKER_ENGINE="20.10.24+dfsg1"
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -ims false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -u true -dv 10.1.0.1
# Without --update the installed container stays, so its image and Docker do too
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -ims false -dv 10.1.0.1 -ud true
# The compression of latest is not known, so the installer tries to pull it
FAKE_DOCKER_ZSTD_IMAGE="onlyoffice/documentserver-ee:latest"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -u true -dv latest

# The update of Docker saves the open documents and stops the databases first, then it starts the containers again
scenario update-docker
FAKE_DOCKER_ENGINE="20.10.24+dfsg1"
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -md example.com
# The update removes a container that was started with --rm, so the installer names it
mkdir -p "$STATE/containers/temporary" && touch "$STATE/containers/temporary/auto-remove"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -dv 10.1.0.1 -ud true
