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

scenario enterprise-with-mail
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -md example.com
FAKE_DATE="2026-02-02T00:00:00"
# The update keeps the secrets, the passwords and the date of the first installation
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# The update of a portal with stopped containers keeps the port of Community Server and the Mail Server that is not outdated
scenario stopped-portal
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -md example.com -cp 8080
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# Community Server that could not start on a taken port gets another one
scenario stopped-portal-new-port
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -cv 12.8.0.1971 -ims false -icp false
stop_containers
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -icp false -cp 8080

# Mail Server of old versions has the database in its own container, so an update replaces it even with the same version
scenario old-mail-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -md example.com
[ "$SKIP_SCENARIO" = "true" ] || sed -i '/^MYSQL_SERVER=/d' "$STATE/containers/onlyoffice-mail-server/env"
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

# Community Server is created again to know the added component
scenario added-component
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false -icp false
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -ims false

scenario workspace-without-mail
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -it workspace -ims false -cp 8080

scenario groups
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -it groups

scenario all-credentials
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -md example.com -mk given-key -js "given secret" -jh CustomHeader -un user -p password \
    -mysqld portal -mysqlu portal_user -mysqlp 'pa$$ word=' -mysqlrp 'root=password' -mysqlmd mail -mysqlmu mail_user -mysqlmp mail_password
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true -skipvc true

scenario external-components
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -mysqlh db.example.com -mysqlprt 3307 -esh search.example.com -esp 9201 \
    -ids false -dip docs.example.com -ims false -mip mail.example.com -mdbip maildb.example.com

scenario docs-as-external-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ics false -ims false -icp false -ies false

scenario mail-as-external-server
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -es true -ics false -ids false -icp false -ies false -md example.com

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
