#!/bin/bash
# Runs install.sh against a fake docker and compares the calls that change something, the warnings and the errors with tests/docker-args/expected; it needs neither Docker nor root.
# After a deliberate change of the calls run it with --update and review the diff of the expected files. The scenarios are in tests/docker-args/scenarios.sh, their names as arguments run only these.

set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1

UPDATE_EXPECTED="false"
[ "${1:-}" != "--update" ] || { UPDATE_EXPECTED="true"; shift; }
ONLY_SCENARIOS=" $* "

EXPECTED_DIR="tests/docker-args/expected"
WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT
FAKE_BIN="$WORK_DIR/bin"
FAILURES=0
CHECKED=0

# The installer runs from a copy that keeps its data in a temporary directory and takes the host for a supported one
prepare_installer () {
    mkdir "$WORK_DIR/installer"
    cp -r install.sh install-Docker common "$WORK_DIR/installer/"
    sed -i 's|^BASE_DIR="/app/${PRODUCT}"|BASE_DIR="$TEST_BASE_DIR"|' "$WORK_DIR/installer/install-Docker/args.sh"
    sed -i -e '/^root_checking() {/a return 0' \
        -e '/^get_os_info() {/a KERNEL="6.8.0"; DIST="Ubuntu"; REV="24.04"; return 0' "$WORK_DIR/installer/common/docker.sh"
    # The settings of the daemon come from the folder "host" of the scenario
    sed -i -E '/grep -/s# (/lib/systemd/system/docker\.service|/etc/default/docker|/etc/docker/daemon\.json)# "$FAKE_DOCKER_STATE/host"\1#' "$WORK_DIR/installer/common/containers.sh"
    # A renamed function would let the installer write to the real /app
    if [ "$(cat "$WORK_DIR/installer/install-Docker/args.sh" "$WORK_DIR/installer/common/"{docker,containers}.sh | grep -cE '^(BASE_DIR="\$TEST_BASE_DIR"|return 0|KERNEL="6\.8\.0")| "\$FAKE_DOCKER_STATE/host"/')" -ne 6 ]; then
        echo "The installer has changed, update prepare_installer in tests/docker-args/check.sh" >&2
        exit 1
    fi
}

fake_command () {
    printf '#!/bin/bash\n%s\n' "$2" > "$FAKE_BIN/$1"
    chmod +x "$FAKE_BIN/$1"
}

# No command of the installer may change the host or ask the network
prepare_fake_commands () {
    local NAME
    mkdir "$FAKE_BIN"
    cp tests/fake-bin/docker "$FAKE_BIN/"
    chmod +x "$FAKE_BIN/docker"
    for NAME in chown dpkg nc netstat service sleep; do
        fake_command "$NAME" ""
    done
    fake_command systemctl 'echo "systemctl $*" >> "$FAKE_DOCKER_STATE/changes.log"'
    for NAME in apt-get dnf yum; do
        fake_command "$NAME" "echo \"Unexpected call: $NAME \$*\" >> \"\$FAKE_DOCKER_STATE/changes.log\"; exit 1"
    done
    fake_command dockerd 'echo "Docker version $(cat "$FAKE_DOCKER_STATE/engine" 2>/dev/null || echo "$FAKE_DOCKER_ENGINE"), build 0000000"'
    fake_command update-fake-docker 'echo "get.docker.com" >> "$FAKE_DOCKER_STATE/changes.log"; [ -z "$FAKE_DOCKER_FAIL_UPDATE" ] || exit 1; echo "29.0.0" > "$FAKE_DOCKER_STATE/engine"'
    # Serves the parts of the installer from its folder, where run_installer starts it, and a script that updates the fake docker: curl <option>... <address> -o <file>
    fake_command curl '[ "${*: -3:1}" = "https://get.docker.com" ] && echo "update-fake-docker" > "${*: -1}" && exit
[[ "${*: -3:1}" == https://download.onlyoffice.com/*/* && "${*: -2:1}" == "-o" ]] && cp "$(cut -d / -f 5- <<< "${*: -3:1}")" "${*: -1}" && exit
echo "Unexpected call: curl $*" >> "$FAKE_DOCKER_STATE/changes.log"; exit 1'
    fake_command date 'echo "$FAKE_DATE"'
    fake_command free 'echo "Mem: 16000"'
    # The ports of other programs, one in a line
    fake_command ss 'sed "s/.*/LISTEN 0 4096 0.0.0.0:& 0.0.0.0:*/" "$FAKE_DOCKER_STATE/busy-ports" 2>/dev/null || true'
    # The update of Docker deletes a file of the replaced package, which this host may have
    fake_command rm '[ "${*: -1}" = "/var/lib/docker/nuke-graph-directory.sh" ] || exec /bin/rm "$@"'
    fake_command ps 'echo "/usr/sbin/dockerd -H fd:// --containerd=/run/containerd/containerd.sock $FAKE_DOCKER_OPTIONS"'
    fake_command hostname 'echo "192.0.2.10"'
}

# Starts a scenario on a host without containers
scenario () {
    finish_scenario
    SCENARIO="$1"
    SKIP_SCENARIO="false"
    [[ "$ONLY_SCENARIOS" == "  " || "$ONLY_SCENARIOS" == *" $SCENARIO "* ]] || SKIP_SCENARIO="true"
    STATE="$WORK_DIR/$SCENARIO"
    ACTUAL="$WORK_DIR/$SCENARIO.txt"
    FAKE_DATE="2026-01-01T00:00:00"
    FAKE_DOCKER_FAIL_RUN=""
    FAKE_DOCKER_FAIL_PULL=""
    FAKE_DOCKER_FAIL_UPDATE=""
    FAKE_DOCKER_ENGINE=""
    FAKE_DOCKER_SERVER=""
    FAKE_DOCKER_DRIVER=""
    FAKE_DOCKER_OPTIONS=""
    FAKE_DOCKER_ZSTD_IMAGE=""
    mkdir "$STATE"
    touch "$STATE/running"
}

# Runs the installer with the given arguments and appends its docker calls, warnings, errors and exit code to the result of the scenario
run_installer () {
    [ "$SKIP_SCENARIO" = "false" ] || return 0
    : > "$STATE/changes.log"
    ( cd "$WORK_DIR/installer" && env -i PATH="$FAKE_BIN:$PATH" HOME="$STATE" TEST_BASE_DIR="$STATE/app" FAKE_DATE="$FAKE_DATE" \
        FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_FAIL_RUN="$FAKE_DOCKER_FAIL_RUN" FAKE_DOCKER_FAIL_PULL="$FAKE_DOCKER_FAIL_PULL" FAKE_DOCKER_FAIL_UPDATE="$FAKE_DOCKER_FAIL_UPDATE" \
        FAKE_DOCKER_ENGINE="$FAKE_DOCKER_ENGINE" FAKE_DOCKER_SERVER="$FAKE_DOCKER_SERVER" \
        FAKE_DOCKER_DRIVER="$FAKE_DOCKER_DRIVER" FAKE_DOCKER_OPTIONS="$FAKE_DOCKER_OPTIONS" FAKE_DOCKER_ZSTD_IMAGE="$FAKE_DOCKER_ZSTD_IMAGE" bash install.sh "$@" < /dev/null ) > "$STATE/output" 2>&1
    local RC=$?
    {
        echo "\$ install.sh $*"
        cat "$STATE/changes.log"
        grep -E '^(Warning|Error): ' "$STATE/output"
        echo "exit code: $RC"
        echo
    } >> "$ACTUAL"
}

# Replaces what differs from run to run: the temporary paths and the random secrets, numbered in the order they appear
normalize () {
    local SECRET NUMBER=0
    sed -i -e "s|$STATE/app|/app/onlyoffice|g" -e "s|$WORK_DIR|<work>|g" "$ACTUAL"
    while IFS= read -r SECRET; do
        NUMBER=$((NUMBER + 1))
        sed -i "s/$SECRET/<random $NUMBER, ${#SECRET} characters>/g" "$ACTUAL"
    done < <(grep -oE "(JWT_SECRET|MACHINEKEY|PASS|PASSWD|PASSWORD)=[A-Za-z0-9]{12,}\b|BY '[A-Za-z0-9]{12,}'" "$ACTUAL" | sed -E "s/^(.*=|BY ')//; s/'$//" | awk '!seen[$0]++')
}

finish_scenario () {
    [ -n "${SCENARIO:-}" ] && [ "$SKIP_SCENARIO" = "false" ] || return 0
    CHECKED=$((CHECKED + 1))
    normalize
    if [ "$UPDATE_EXPECTED" = "true" ]; then
        cp "$ACTUAL" "$EXPECTED_DIR/$SCENARIO.txt"
        echo "saved: $SCENARIO"
    elif diff -u --label "expected/$SCENARIO.txt" --label "actual" "$EXPECTED_DIR/$SCENARIO.txt" "$ACTUAL"; then
        echo "ok: $SCENARIO"
    else
        FAILURES=$((FAILURES + 1))
        echo "FAILED: $SCENARIO, the last lines of the installer:"
        tail -n 20 "$STATE/output"
    fi
}

prepare_installer
prepare_fake_commands
mkdir -p "$EXPECTED_DIR"
source tests/docker-args/scenarios.sh
finish_scenario

[ "$CHECKED" -ne 0 ] || { echo "No scenario is named:$ONLY_SCENARIOS" >&2; exit 1; }
if [ "$FAILURES" -ne 0 ]; then
    echo "$FAILURES scenario(s) differ; if the change is deliberate, run: bash tests/docker-args/check.sh --update"
    exit 1
fi
