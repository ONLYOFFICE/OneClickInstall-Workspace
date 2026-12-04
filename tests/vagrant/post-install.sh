#!/bin/bash

set -e

export TERM=xterm-256color

SERVICES_SYSTEMD=(
  "monoserve.service"
  "monoserveApiSystem.service"
  "onlyofficeFilesTrashCleaner.service"
  "onlyofficeBackup.service"
  "onlyofficeControlPanel.service"
  "onlyofficeFeed.service"
  "onlyofficeIndex.service"
  "onlyofficeJabber.service"
  "onlyofficeMailAggregator.service"
  "onlyofficeMailCleaner.service"
  "onlyofficeMailImap.service"
  "onlyofficeMailWatchdog.service"
  "onlyofficeNotify.service"
  "onlyofficeRadicale.service"
  "onlyofficeSocketIO.service"
  "onlyofficeSsoAuth.service"
  "onlyofficeStorageEncryption.service"
  "onlyofficeStorageMigrate.service"
  "onlyofficeTelegram.service"
  "onlyofficeThumb.service"
  "onlyofficeThumbnailBuilder.service"
  "onlyofficeUrlShortener.service"
  "onlyofficeWebDav.service"
  "ds-converter.service"
  "ds-docservice.service"
)

get_colors() {
  export LINE_SEPARATOR="-----------------------------------------"
  export COLOR_BLUE=$'\e[34m' COLOR_GREEN=$'\e[32m' COLOR_RED=$'\e[31m' COLOR_RESET=$'\e[0m' COLOR_YELLOW=$'\e[33m'
}

healthcheck_systemd_services() {
  local failed=0 service services=() unstable=() restarts pass=0 deadline=$((SECONDS + 300))
  local -A previous_restarts=()
  # Installation types such as GROUPS do not install every service, so only the installed units are checked
  for service in "${SERVICES_SYSTEMD[@]}"; do
    if systemctl cat "$service" >/dev/null 2>&1; then
      services+=("$service")
    else
      echo "${COLOR_YELLOW}[SKIP] Service ${service} is not installed${COLOR_RESET}"
    fi
  done
  [ "${#services[@]}" -gt 0 ] || { echo "::error::None of the checked services is installed"; return 1; }
  # Some services (onlyofficeIndex) restart a few times while their dependencies start, so wait until every service is active and has not restarted since the previous pass
  while :; do
    pass=$((pass + 1))
    unstable=()
    for service in "${services[@]}"; do
      restarts=$(systemctl show -p NRestarts --value "$service")
      if ! systemctl is-active --quiet "$service" || [ "$restarts" != "${previous_restarts[$service]:-}" ]; then
        unstable+=("$service")
      fi
      previous_restarts[$service]="$restarts"
    done
    if [ "${#unstable[@]}" -eq 0 ] || [ "$SECONDS" -ge "$deadline" ]; then break; fi
    # The first pass only records the restart counters
    [ "$pass" -eq 1 ] || echo "Waiting for services to settle: ${unstable[*]}"
    sleep 10
  done
  for service in "${services[@]}"; do
    if [[ " ${unstable[*]} " != *" ${service} "* ]]; then
      echo "${COLOR_GREEN}[OK] Service ${service} is running${COLOR_RESET}"
    elif systemctl is-active --quiet "$service"; then
      echo "${COLOR_RED}[FAILED] Service ${service} keeps restarting${COLOR_RESET}"
      echo "::error::Service ${service} keeps restarting"
      failed=1
    else
      echo "${COLOR_RED}[FAILED] Service ${service} is not running${COLOR_RESET}"
      echo "::error::Service ${service} is not running"
      failed=1
    fi
  done
  return $failed
}

services_logs() {
  for service in "${SERVICES_SYSTEMD[@]}"; do
    echo $LINE_SEPARATOR && echo "${COLOR_GREEN}Check logs for systemd service: $service${COLOR_RESET}" && echo $LINE_SEPARATOR
    journalctl -u "$service" -n 30 || true
  done

  local MAIN_LOGS_DIR="/var/log/onlyoffice"
  local DOCS_LOGS_DIR="${MAIN_LOGS_DIR}/documentserver"

  for LOGS_DIR in "${MAIN_LOGS_DIR}" "${DOCS_LOGS_DIR}"; do
    echo $LINE_SEPARATOR && echo "${COLOR_YELLOW}Check logs for $(basename "${LOGS_DIR}" | tr '[:lower:]' '[:upper:]')${COLOR_RESET}" && echo $LINE_SEPARATOR
    find "${LOGS_DIR}" -maxdepth 2 -type f -name "*.log" ! -name "*sql*" ! -name "*nginx*" 2>/dev/null | while read -r FILE; do
      echo $LINE_SEPARATOR && echo "${COLOR_GREEN}Logs from file: ${FILE}${COLOR_RESET}" && echo $LINE_SEPARATOR
      tail -30 "${FILE}" || true
    done
  done
}

main() {
  get_colors

  case "${1:-logs}" in
    healthcheck)
      echo "${COLOR_BLUE}${LINE_SEPARATOR}${COLOR_RESET}"
      echo "${COLOR_BLUE}HEALTH CHECK OF SYSTEMD SERVICES${COLOR_RESET}"
      echo "${COLOR_BLUE}${LINE_SEPARATOR}${COLOR_RESET}"
      healthcheck_systemd_services
      ;;
    logs)
      echo "${COLOR_BLUE}${LINE_SEPARATOR}${COLOR_RESET}"
      echo "${COLOR_BLUE}COLLECTING SERVICE LOGS${COLOR_RESET}"
      echo "${COLOR_BLUE}${LINE_SEPARATOR}${COLOR_RESET}"
      services_logs
      ;;
    *)
      echo "Usage: $0 [healthcheck|logs]"
      exit 1
      ;;
  esac
}

main "$@"
