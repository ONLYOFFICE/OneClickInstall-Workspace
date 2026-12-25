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
    # A renamed function would let the installer write to the real /app
    if [ "$(cat "$WORK_DIR/installer/install-Docker/args.sh" "$WORK_DIR/installer/common/docker.sh" | grep -cE '^(BASE_DIR="\$TEST_BASE_DIR"|return 0|KERNEL="6\.8\.0")')" -ne 3 ]; then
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
    for NAME in chown nc netstat service sleep ss; do
        fake_command "$NAME" ""
    done
    for NAME in apt-get dnf systemctl yum; do
        fake_command "$NAME" "echo \"Unexpected call: $NAME \$*\" >> \"\$FAKE_DOCKER_STATE/changes.log\"; exit 1"
    done
    # Serves the parts of the installer from its folder, where run_installer starts it: curl <option>... <address of the part> -o <file>
    fake_command curl '[[ "${*: -3:1}" == https://download.onlyoffice.com/*/* && "${*: -2:1}" == "-o" ]] && cp "$(cut -d / -f 5- <<< "${*: -3:1}")" "${*: -1}" && exit
echo "Unexpected call: curl $*" >> "$FAKE_DOCKER_STATE/changes.log"; exit 1'
    fake_command date 'echo "$FAKE_DATE"'
    fake_command free 'echo "Mem: 16000"'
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
    FAKE_DOCKER_ENGINE=""
    FAKE_DOCKER_SERVER=""
    mkdir "$STATE"
    touch "$STATE/running"
}

# Runs the installer with the given arguments and appends its docker calls, warnings, errors and exit code to the result of the scenario
run_installer () {
    [ "$SKIP_SCENARIO" = "false" ] || return 0
    : > "$STATE/changes.log"
    ( cd "$WORK_DIR/installer" && env -i PATH="$FAKE_BIN:$PATH" HOME="$STATE" TEST_BASE_DIR="$STATE/app" FAKE_DATE="$FAKE_DATE" \
        FAKE_DOCKER_STATE="$STATE" FAKE_DOCKER_FAIL_RUN="$FAKE_DOCKER_FAIL_RUN" FAKE_DOCKER_FAIL_PULL="$FAKE_DOCKER_FAIL_PULL" \
        FAKE_DOCKER_ENGINE="$FAKE_DOCKER_ENGINE" FAKE_DOCKER_SERVER="$FAKE_DOCKER_SERVER" bash install.sh "$@" < /dev/null ) > "$STATE/output" 2>&1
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
    done < <(grep -oE '(JWT_SECRET|MACHINEKEY)=[A-Za-z0-9]{12,}\b' "$ACTUAL" | awk -F= '!seen[$2]++ {print $2}')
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
