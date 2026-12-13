#!/usr/bin/env bash
# Runs as root in the test instance and checks a step of the upgrade test.
# Usage: verify_upgrade.sh <mode> <version>
#   old  1.0.x with the PHP web front-end
#   new  current version, configuration converted
set -u

MODE="$1"
VERSION="$2"
SERVICE=firestation-gateway.service
WEB_SERVICE=firestation-gateway-web.service
INSTALL=/opt/firestation-gateway
CONFIG="${INSTALL}/config.yaml"
ALARM_FILE=/tmp/firestation_gw_rwm_active
FAILED=0

check() { # <description> <command...>
  local description="$1"; shift
  if "$@"; then echo "ok:   ${description}"; else echo "FAIL: ${description}"; FAILED=1; fi
}
not() { ! "$@"; }
wait_for() { # <seconds> <command...>
  local seconds="$1" i; shift
  for ((i = 0; i < seconds; i++)); do
    "$@" &> /dev/null && return 0
    sleep 1
  done
  "$@"
}
is_active() { systemctl is-active --quiet "$1"; }
installed_version() {
  "${INSTALL}/venv/bin/python3" -c 'import firestation_gateway as f; print(f.__version__)'
}
web_answers() { # <path>
  local code
  code="$(curl -sk -o /dev/null -w '%{http_code}' "https://localhost:8080$1")"
  [[ "${code}" == 200 || "${code}" == 302 ]] ||
    { echo "      HTTP ${code}" >&2; return 1; }
}
# SDS with the own text and destination in the log since <time>
sds_logged() {
  journalctl -u "${SERVICE}" --since "$1" --no-pager -o cat |
    grep -F "F-RWM Upgradetest" | grep -qF 1234567
}
check_alarm() { # simulated alarm of the smoke detector (signal > 9 s)
  local since
  # the gateway has to see the input inactive first
  rm -f "${ALARM_FILE}"
  sleep 2
  since="$(date '+%F %T')"
  sudo -u pi touch "${ALARM_FILE}"
  check "alarm: SDS with own text and destination" wait_for 30 sds_logged "${since}"
  rm -f "${ALARM_FILE}"
}

check "version ${VERSION} installed" test "$(installed_version)" = "${VERSION}"

case "${MODE}" in
  old)
    check "gateway active" wait_for 10 is_active "${SERVICE}"
    check "gateway runs as pi" test "$(systemctl show --property User --value "${SERVICE}")" = pi
    check "Apache active" is_active apache2
    check "PHP web front-end answers" wait_for 10 web_answers /login.php
    check "sudoers rule of the PHP web front-end" test -f /etc/sudoers.d/99-firestation-web
    check_alarm
    ;;
  new)
    check "gateway active" wait_for 30 is_active "${SERVICE}"
    check "configuration converted to version 2" grep -q "^version: 2" "${CONFIG}"
    check "own text kept" grep -qF "F-RWM Upgradetest" "${CONFIG}"
    check "tokens removed from the configuration" not grep -qE "token: *[\"']?(XYZ|ABC)" "${CONFIG}"
    check "tokens in secrets.yaml" grep -q "XYZ" "${INSTALL}/secrets.yaml"
    check "secrets.yaml only readable by pi" test "$(stat -c '%U %a' "${INSTALL}/secrets.yaml")" = "pi 600"
    check "backup of the old configuration" compgen -G "${CONFIG}.*.bak" > /dev/null
    check "PHP web front-end removed" test ! -e "${INSTALL}/web"
    check "Apache site removed" test ! -e "/etc/apache2/sites-available/$(hostname).local.conf"
    check "sudoers rule removed" test ! -e /etc/sudoers.d/99-firestation-web
    check_alarm
    ;;
  *)
    echo "unknown mode: ${MODE}" >&2
    exit 2
    ;;
esac

if [[ "${FAILED}" -ne 0 ]]; then
  echo "--- journal ---"
  journalctl -u "${SERVICE}" -u "${WEB_SERVICE}" -u apache2 -n 60 --no-pager
  echo "TESTS FAILED"
  exit 1
fi
