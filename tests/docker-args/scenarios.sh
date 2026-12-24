#!/bin/bash
# Scenarios of tests/docker-args/check.sh for ONLYOFFICE Workspace

# Without versions the installer would ask the registry
OLD_VERSIONS=(-cv 12.8.0.1971 -dv 10.0.0 -cpv 3.5.5.549 -mv 1.6.75)
NEW_VERSIONS=(-cv 12.9.2.2000 -dv 10.0.5 -cpv 3.6.2.554 -mv 1.6.76)
HOST_OPTIONS=(-skiphc true -skipdc true -ms false -noni true)

scenario enterprise-with-mail
run_installer "${HOST_OPTIONS[@]}" "${OLD_VERSIONS[@]}" -md example.com
FAKE_DATE="2026-02-02T00:00:00"
# The update keeps the secrets, the passwords and the date of the first installation
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true
run_installer "${HOST_OPTIONS[@]}" "${NEW_VERSIONS[@]}" -u true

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
