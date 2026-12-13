#!/usr/bin/env bash
# Runs as root in the test instance after the installation and checks the
# installed gateway, the web front-end and the service control.
#
# Environment: FSG_WEB_PASSWORD (from the output of the installer)
set -u

SERVICE=firestation-gateway.service
WEB_SERVICE=firestation-gateway-web.service
INSTALL=/opt/firestation-gateway
STATUS=/run/firestation-gateway/status.json
WEB=https://localhost:8080
JAR="$(mktemp)"
trap 'rm -f "${JAR}"' EXIT
FAILED=0

fail() { echo "FAIL: $*"; FAILED=1; }
ok() { echo "ok:   $*"; }
check() { # <description> <command...>
  local description="$1"; shift
  if "$@"; then ok "${description}"; else fail "${description}"; fi
}
not() { ! "$@"; }
# <seconds> <command...>: wait until the command succeeds
wait_for() {
  local seconds="$1"; shift
  local i
  for ((i = 0; i < seconds; i++)); do
    "$@" &> /dev/null && return 0
    sleep 1
  done
  "$@"
}
as_pi() { sudo -u pi "$@"; }
is_active() { systemctl is-active --quiet "$1"; }
# stopped on purpose: "inactive", not "deactivating" (still stopping) and
# not "failed" (the web front-end shows "ausgefallen")
is_stopped() {
  local state
  state="$(systemctl is-active "$1")"
  [[ "${state}" == inactive ]] || { echo "      state: ${state}" >&2; return 1; }
}
main_pid() { systemctl show --property MainPID --value "${SERVICE}"; }
pid_changed() { [[ "$(main_pid)" != "$1" && "$(main_pid)" != 0 ]]; }
status_value() { # <python expression on 'status'>
  python3 -c "import json,sys; status=json.load(open('${STATUS}')); print($1)" 2> /dev/null
}
status_running() { [[ "$(status_value 'status["state"]')" == running ]]; }
has_event() { # <producer> <event>
  [[ "$(status_value "any(e['producer']=='$1' and e['event']=='$2' for e in status['events'])")" == True ]]
}

web() { curl -sk -b "${JAR}" -c "${JAR}" "$@"; }
http_code() { web -o /dev/null -w '%{http_code}' "$@"; }
csrf() { # <path>
  web "${WEB}$1" | grep -o 'name="csrf" value="[^"]*"' | head -1 | sed 's/.*value="//; s/"$//'
}
post() { # <path> [<page with the form>] -> http code
  local token
  token="$(csrf "${2:-/}")"
  http_code --data-urlencode "csrf=${token}" "${WEB}$1"
}
# <verb> [<page with the form>]: start/stop/restart from the web front-end;
# shows the error message of the web front-end (flash) if there is one
control() {
  local code msg
  code="$(post "/service/$1" "${2:-/}")"
  msg="$(web "${WEB}/" | sed -n 's/.*<p class="msg error">\(.*\)<\/p>.*/\1/p')"
  [[ -z "${msg}" ]] || echo "      web front-end: ${msg}" >&2
  [[ "${code}" == 303 && -z "${msg}" ]]
}
login_page_ok() { [[ "$(http_code "${WEB}/login")" == 200 ]]; }
page_has() { web "${WEB}$1" | grep -qF "$2"; }

echo "--- installation ---"
check "gateway service active" is_active "${SERVICE}"
check "web service active" is_active "${WEB_SERVICE}"
check "gateway runs as pi" test "$(systemctl show --property User --value "${SERVICE}")" = pi
check "config only readable by pi" test "$(stat -c '%U %a' "${INSTALL}/config.yaml")" = "pi 600"
check "config valid" as_pi "${INSTALL}/venv/bin/firestation-gw" --check-config --config "${INSTALL}/config.yaml"
check "status file: running" wait_for 30 status_running
check "polkit rule installed" test -f /etc/polkit-1/rules.d/50-firestation-gateway.rules
check "no Apache" not systemctl is-active --quiet apache2

echo "--- polkit ---"
check "pi may not restart other units" not as_pi systemctl --no-ask-password restart fsg-test-other.service 2> /dev/null
check "pi may not disable the gateway" not as_pi systemctl --no-ask-password disable "${SERVICE}" 2> /dev/null
check "pi may not reload the gateway" not as_pi systemctl --no-ask-password reload "${SERVICE}" 2> /dev/null
check "other unit still active" is_active fsg-test-other.service
check "pi may restart the gateway" as_pi systemctl --no-ask-password restart "${SERVICE}"
check "pi may stop the gateway" as_pi systemctl --no-ask-password stop "${SERVICE}"
check "pi may start the gateway" as_pi systemctl --no-ask-password start "${SERVICE}"
check "gateway running again" wait_for 30 status_running

echo "--- web front-end ---"
check "HTTPS answers" wait_for 30 login_page_ok
check "certificate created" test -f "${INSTALL}/web-cert.pem"
check "wrong password rejected" test "$(http_code --data-urlencode "password=falsch" --data-urlencode "csrf=$(csrf /login)" "${WEB}/login")" = 200
check "login" test "$(http_code --data-urlencode "password=${FSG_WEB_PASSWORD:-}" --data-urlencode "csrf=$(csrf /login)" "${WEB}/login")" = 303
check "status page: gateway runs" page_has / "Das Gateway läuft."
check "status page: buttons" page_has / 'action="/service/restart"'
check "log page shows the journal" page_has /log "firestation"
check "config page" page_has /config "Input1"

echo "--- alarm (simulated input) ---"
as_pi touch /tmp/firestation_gw_input1_active
check "event 'alarm' of Input1" wait_for 20 has_event Input1 alarm
as_pi rm -f /tmp/firestation_gw_input1_active
check "event 'idle' of Input1" wait_for 20 has_event Input1 idle

echo "--- service control from the web front-end ---"
pid="$(main_pid)"
check "restart: accepted" control restart
check "restart: new process" wait_for 30 pid_changed "${pid}"
check "restart: running again" wait_for 30 is_active "${SERVICE}"

check "stop: confirmation page" page_has /service/stop "keine Alarme weitergeleitet"
check "stop: accepted" control stop /service/stop
check "stop: stopped" wait_for 60 is_stopped "${SERVICE}"
check "stop: status page" page_has / "Das Gateway ist gestoppt."
check "stop: banner on other pages" page_has /help "Das Gateway ist gestoppt."
check "stop: start button" page_has / 'action="/service/start"'

check "start: accepted" control start
check "start: running" wait_for 30 is_active "${SERVICE}"
check "start: status file" wait_for 30 status_running
check "start: status page" wait_for 10 page_has / "Das Gateway läuft."

echo "--- reload (as after saving in the web front-end) ---"
pid="$(main_pid)"
systemctl reload "${SERVICE}"
check "reload: status file running" wait_for 30 status_running
check "reload: still same process" test "$(main_pid)" = "${pid}"

if [[ "${FAILED}" -ne 0 ]]; then
  echo "--- journal ---"
  journalctl -u "${SERVICE}" -u "${WEB_SERVICE}" -n 60 --no-pager
  echo "--- polkit ---"
  systemctl status polkit.service --no-pager -n 0 2>&1 | head -5
  ls -l /etc/polkit-1/rules.d/ 2>&1
  journalctl -u polkit.service -n 30 --no-pager
  echo "TESTS FAILED"
  exit 1
fi
echo "all tests passed"
