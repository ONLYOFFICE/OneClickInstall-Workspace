#!/bin/bash

# Helpers of the DEB installers, loaded after common/lib.sh. OneClickInstall-Docs, OneClickInstall-Workspace and DocSpace-buildtools have the same file: change all the copies, tests/lint/shared-files.sh compares them

# Runs apt-get, which waits up to 60 seconds for the dpkg lock
apt_get() {
    apt-get -o DPkg::Lock::Timeout=60 "$@"
}

# Stops apt auto-updates and their running jobs, which hold the dpkg lock. Only the units that were active are started again, so a host with auto-updates disabled stays that way
pause_apt_timers() {
    local APT_UNIT
    APT_UNITS_TO_RESTORE=()
    for APT_UNIT in apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service; do
        ! systemctl is-active --quiet "${APT_UNIT}" || APT_UNITS_TO_RESTORE+=("${APT_UNIT}")
    done
    systemctl stop apt-daily.timer apt-daily-upgrade.timer apt-daily.service apt-daily-upgrade.service unattended-upgrades.service >/dev/null 2>&1 || true
}

# Starts the units stopped by pause_apt_timers, for the EXIT trap of the installer
resume_apt_timers() {
    [ "${#APT_UNITS_TO_RESTORE[@]}" -eq 0 ] || systemctl start "${APT_UNITS_TO_RESTORE[@]}" >/dev/null 2>&1 || true
}

# Waits up to 60 seconds for another package manager to finish; apt_get itself waits for a slower one
wait_for_dpkg_lock() {
    fuser /var/lib/dpkg/lock-frontend &>/dev/null || return 0
    echo "Waiting for /var/lib/dpkg/lock-frontend to be released (up to 60 seconds)..."
    timeout 60 bash -c 'while fuser /var/lib/dpkg/lock-frontend &>/dev/null; do sleep 1; done' || true
}

# Saves the signing key of a repository as a keyring; with a fingerprint only a file that holds just this primary key is accepted: install_repo_key <URL> <keyring> [fingerprint]
install_repo_key() {
    local KEY_URL="$1" KEYRING="$2" KEY_FINGERPRINT="${3:-}" KEY_DIR
    KEY_DIR=$(mktemp -d)
    if ! { curl -fsSL --retry 3 --connect-timeout 30 --max-time 120 "${KEY_URL}" -o "${KEY_DIR}/key" \
        && gpg --batch --yes --dearmor -o "${KEY_DIR}/keyring" "${KEY_DIR}/key" \
        && { [ -z "${KEY_FINGERPRINT}" ] || [ "$(gpg --show-keys --with-colons "${KEY_DIR}/keyring" | awk -F: '/^pub:/ {primary=1; next} primary && /^fpr:/ {print $10; primary=0}' | sort | xargs)" = "${KEY_FINGERPRINT}" ]; } \
        && install -m 644 "${KEY_DIR}/keyring" "${KEYRING}"; }; then
        rm -rf "${KEY_DIR}"
        die "the signing key ${KEY_URL} could not be downloaded or is not the expected one"
    fi
    rm -rf "${KEY_DIR}"
}

# Answers a question of a package before its installation: set_debconf <package> <question> <type> <value>
set_debconf() {
    printf '%s %s %s %s\n' "$@" | debconf-set-selections
}
