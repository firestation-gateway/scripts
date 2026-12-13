#!/usr/bin/env bash
# Tests of app/fsg/fsg.func without root: system commands (systemctl,
# apt-get, sudo, ...) are replaced by stubs which log their calls.
#
# Usage: tests/test_fsg.sh <path to a venv with firestation-gateway[web]>
#   e.g. tests/test_fsg.sh ../firestation-gateway/venv

set -u

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GW_VENV="$(cd "${1:?path to venv with firestation-gateway}" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
FAILED=0

fail() { echo "FAIL: $*"; FAILED=1; }
not() { ! "$@"; }  # in this shell: the functions of fsg.func are known
ok() { echo "ok:   $*"; }
check() { # <description> <command...>
  local description="$1"; shift
  if "$@"; then ok "${description}"; else fail "${description}"; fi
}

# --- stubs ---
STUBS="${TMP}/stubs"
mkdir -p "${STUBS}"
for cmd in systemctl apt-get a2dissite usermod; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\n' "${cmd}" "${TMP}" > "${STUBS}/${cmd}"
done
# pkaction --version: version from ${PKACTION_VERSION}
cat > "${STUBS}/pkaction" <<'EOF'
#!/bin/bash
echo "pkaction version ${PKACTION_VERSION}"
EOF
# sudo -u <user> <command>: run as the current user
cat > "${STUBS}/sudo" <<'EOF'
#!/bin/bash
[[ "$1" == "-u" ]] && shift 2
exec "$@"
EOF
chmod +x "${STUBS}"/*
export PATH="${STUBS}:${PATH}"

# fake installation: wrappers of the given venv
new_install() { # <dir> [old]
  mkdir -p "$1/venv/bin"
  for app in python3 firestation-gw firestation-gw-web; do
    if [[ "${2:-}" == "old" ]]; then
      printf '#!/bin/bash\nexit 1\n' > "$1/venv/bin/${app}"
    else
      printf '#!/bin/bash\nexec "%s/bin/%s" "$@"\n' "${GW_VENV}" "${app}" > "$1/venv/bin/${app}"
    fi
    chmod +x "$1/venv/bin/${app}"
  done
}

load() { # source the functions with the test paths
  export FSG_INSTALL_PATH="$1"
  export FSG_SYSTEMD_DIR="${TMP}/systemd"
  export FSG_APACHE_DIR="${TMP}/apache2"
  export FSG_SUDOERS_FILE="${TMP}/sudoers"
  export FSG_POLKIT_DIR="${TMP}/polkit/rules.d"
  mkdir -p "${FSG_SYSTEMD_DIR}"
  unset __FSG_CORE_SOURCED__ __FSG_CORE_LOADED__
  # shellcheck source=/dev/null
  source "${SCRIPTS_DIR}/misc/core.func"
  # shellcheck source=/dev/null
  source "${SCRIPTS_DIR}/app/fsg/fsg.func"
  core_load
  FSG_USER="$(id -un)"
  OPT_FORCE=1
}

verify_unit() { # <file>
  command -v systemd-analyze >/dev/null || return 0
  local out
  out=$(systemd-analyze verify "$1" 2>&1 | grep -v "Failed to prepare filename\|not executable\|No such file")
  [[ -z "${out}" ]] || { echo "${out}"; return 1; }
}

# --- gateway unit ---
new_install "${TMP}/new"
load "${TMP}/new"
fsg_service_unit > "${TMP}/firestation-gateway.service"
unit="$(cat "${TMP}/firestation-gateway.service")"
check "new version: Type=notify" grep -q "^Type=notify" <<< "${unit}"
check "new version: RuntimeDirectory" grep -q "^RuntimeDirectory=firestation-gateway" <<< "${unit}"
check "new version: ExecReload with \$MAINPID" grep -qF 'ExecReload=/bin/kill -HUP $MAINPID' <<< "${unit}"
check "never gives up restarting" grep -q "^StartLimitIntervalSec=0" <<< "${unit}"
check "gateway unit is valid" verify_unit "${TMP}/firestation-gateway.service"

new_install "${TMP}/old" old
load "${TMP}/old"
unit="$(fsg_service_unit)"
check "old version: no Type=notify" not grep -q "Type=notify" <<< "${unit}"
check "old version: no ExecReload" not grep -q "ExecReload" <<< "${unit}"
check "old version: no web front-end" not fsg_supports_web

# --- web unit ---
load "${TMP}/new"
check "new version: web front-end" fsg_supports_web
fsg_web_service_unit > "${TMP}/firestation-gateway-web.service"
unit="$(cat "${TMP}/firestation-gateway-web.service")"
check "web unit: status file given" grep -q -- "--status-file /run/firestation-gateway/status.json" <<< "${unit}"
check "web unit: journal group" grep -q "^SupplementaryGroups=systemd-journal" <<< "${unit}"
check "web unit is valid" verify_unit "${TMP}/firestation-gateway-web.service"

# --- polkit rule (start, stop, restart from the web front-end) ---
rule_file="${TMP}/polkit/rules.d/50-firestation-gateway.rules"
PKACTION_VERSION=0.105 setup_polkit_rule > /dev/null
check "old polkit: no rule" test ! -e "${rule_file}"
PKACTION_VERSION=122 setup_polkit_rule > /dev/null
check "polkit rule written" test -f "${rule_file}"
check "polkit restarted (loads the rule)" grep -q "^systemctl try-restart polkit.service$" "${TMP}/calls"
check "polkit rule readable for polkitd" test "$(stat -c %a "${rule_file}")" = "644"
rule="$(cat "${rule_file}")"
check "rule: only the gateway unit" grep -qF 'action.lookup("unit") == "firestation-gateway.service"' <<< "${rule}"
check "rule: only start, stop, restart" grep -qF '["start", "stop", "restart"].indexOf(action.lookup("verb"))' <<< "${rule}"
check "rule: only the gateway user" grep -qF "subject.user == \"${FSG_USER}\"" <<< "${rule}"
check "rule: no other result" test "$(grep -c "polkit.Result" <<< "${rule}")" = "1"
check "installer adds the rule" grep -q "^  setup_polkit_rule$" "${SCRIPTS_DIR}/app/fsg/fsg.func"
PKACTION_VERSION=0.106 check "polkit 0.106 supports JS" fsg_polkit_supports_js
PKACTION_VERSION=0.105 check "polkit 0.105 does not" not fsg_polkit_supports_js
PKACTION_VERSION=128 check "polkit 128 supports JS" fsg_polkit_supports_js

# --- virtual environment (python3-venv) ---
# python3 stub: 'python3 -m venv' works only after apt-get installed
# python3-venv (like Debian without the package: ensurepip missing)
venv_test() { # [preinstalled]: fsg_create_venv with stubs, in a subshell
  local stubs="${TMP}/venv-stubs"
  rm -rf "${stubs}" "${TMP}/venv-calls" "${TMP}/has-venv" "${TMP}/venv"
  mkdir -p "${stubs}"
  [[ "${1:-}" == preinstalled ]] && touch "${TMP}/has-venv"
  cat > "${stubs}/python3" <<STUB
#!/bin/bash
echo "python3 \$*" >> "${TMP}/venv-calls"
# like the real venv module: the hint goes to stdout
[[ -e "${TMP}/has-venv" ]] || { echo "ensurepip is not available"; exit 1; }
mkdir -p "\${@: -1}/bin"
STUB
  cat > "${stubs}/apt-get" <<STUB
#!/bin/bash
echo "apt-get \$*" >> "${TMP}/venv-calls"
[[ " \$* " == *" python3-venv "* ]] && touch "${TMP}/has-venv"
exit 0
STUB
  chmod +x "${stubs}"/*
  ( PATH="${stubs}:${PATH}"; fsg_create_venv "${TMP}/venv" ) > "${TMP}/venv-output" 2>&1
}
venv_test preinstalled
check "venv: created" test -d "${TMP}/venv/bin"
check "venv: python3-venv not installed if present" not grep -q "^apt-get" "${TMP}/venv-calls"
venv_test
check "venv: python3-venv installed if missing" grep -q "^apt-get install .*python3-venv" "${TMP}/venv-calls"
check "venv: created after installing python3-venv" test -d "${TMP}/venv/bin"
check "venv: no ensurepip hint from the first attempt" not grep -q "ensurepip" "${TMP}/venv-output"
check "installer creates the venv with fsg_create_venv" grep -q '^  fsg_create_venv "${path}/venv"$' "${SCRIPTS_DIR}/app/fsg/fsg.func"

# --- source of the installer (FSG_REF) and local wheel (FSG_WHEEL) ---
# curl stub: logs the call, answers "9.9.9" (latest_version)
CURL_STUBS="${TMP}/curl-stubs"
mkdir -p "${CURL_STUBS}"
cat > "${CURL_STUBS}/curl" <<STUB
#!/bin/bash
echo "curl \$*" >> "${TMP}/curl-calls"
echo "9.9.9"
STUB
chmod +x "${CURL_STUBS}/curl"
with_curl() { # <command...>: with the curl stub, in a subshell
  rm -f "${TMP}/curl-calls"
  touch "${TMP}/curl-calls"
  ( PATH="${CURL_STUBS}:${PATH}"; "$@" )
}
RAW=https://raw.githubusercontent.com/firestation-gateway/scripts

unset FSG_REF FSG_WHEEL
load "${TMP}/new"
check "latest version: default" test "$(with_curl fsg_latest_version)" = "9.9.9"
check "latest version: from main" grep -qF "${RAW}/main/app/fsg/latest_version" "${TMP}/curl-calls"
check "install version: latest release" test "$(with_curl fsg_install_version)" = "9.9.9"
wheel_path="$(with_curl fsg_get_wheel "${TMP}" 9.9.9)"
check "wheel: downloaded from the release" grep -qF "releases/download/9.9.9/firestation_gateway-9.9.9-py3-none-any.whl" "${TMP}/curl-calls"
check "wheel: path of the download" test "${wheel_path}" = "${TMP}/firestation_gateway-9.9.9-py3-none-any.whl"

export FSG_REF=release/2.0.0
load "${TMP}/new"
with_curl fsg_latest_version > /dev/null
check "FSG_REF: latest version from the branch" grep -qF "${RAW}/release/2.0.0/app/fsg/latest_version" "${TMP}/curl-calls"
unset FSG_REF

mkdir -p "${TMP}/wheels"
touch "${TMP}/wheels/firestation_gateway-2.0.0rc1-py3-none-any.whl"
export FSG_WHEEL=firestation_gateway-2.0.0rc1-py3-none-any.whl
load "${TMP}/new"
check "FSG_WHEEL: version of the wheel" test "$(cd "${TMP}/wheels" && with_curl fsg_install_version)" = "2.0.0rc1"
wheel_path="$(cd "${TMP}/wheels" && with_curl fsg_get_wheel "${TMP}" 2.0.0rc1)"
check "FSG_WHEEL: absolute path (install_fsg changes the directory)" test "${wheel_path}" = "${TMP}/wheels/${FSG_WHEEL}"
check "FSG_WHEEL: nothing downloaded" test ! -s "${TMP}/curl-calls"
check "FSG_WHEEL: missing file is an error" not with_curl fsg_get_wheel "${TMP}" 2.0.0rc1 2> /dev/null
unset FSG_WHEEL

installer="$(cat "${SCRIPTS_DIR}/installFSG.sh")"
check "installer: functions from FSG_REF" grep -qF 'scripts/${FSG_REF}/misc/core.func' <<< "${installer}"
check "installer: fsg.func from FSG_REF" grep -qF 'scripts/${FSG_REF}/app/fsg/fsg.func' <<< "${installer}"
check "installer: FSG_REF defaults to main" grep -qF 'FSG_REF="${FSG_REF:-main}"' <<< "${installer}"
check "installer: wheel with fsg_get_wheel" grep -q 'fsg_get_wheel ' <<< "${installer}"
fixed_branch() { # URLs with a fixed branch (license comments aside)
  grep -h "scripts/main/" "${SCRIPTS_DIR}/installFSG.sh" "${SCRIPTS_DIR}/app/fsg/fsg.func" |
    grep -v "License:"
}
check "no fixed branch left" not fixed_branch

# --- remove old PHP front-end ---
site="$(hostname).local.conf"
setup_apache() { # [other site]
  rm -rf "${FSG_APACHE_DIR}" "${TMP}/calls"
  mkdir -p "${FSG_APACHE_DIR}/sites-available" "${FSG_APACHE_DIR}/sites-enabled"
  touch "${FSG_APACHE_DIR}/sites-available/${site}" "${FSG_APACHE_DIR}/sites-enabled/${site}"
  touch "${FSG_APACHE_DIR}/sites-enabled/000-default.conf"
  [[ -n "${1:-}" ]] && touch "${FSG_APACHE_DIR}/sites-enabled/$1"
  echo "www-data ALL=..." > "${FSG_SUDOERS_FILE}"
  mkdir -p "${FSG_INSTALL_PATH}/web"
}

setup_apache
remove_old_webfrontend > /dev/null
check "PHP site removed" test ! -e "${FSG_APACHE_DIR}/sites-available/${site}"
check "sudoers rule removed" test ! -e "${FSG_SUDOERS_FILE}"
check "PHP files removed" test ! -e "${FSG_INSTALL_PATH}/web"
check "Apache purged" grep -q "apt-get purge -y -qq apache2" "${TMP}/calls"

setup_apache other.conf
output=$(remove_old_webfrontend)
check "Apache kept for other sites" not grep -q "apt-get purge" "${TMP}/calls"
check "warning about other sites" grep -q "other.conf" <<< "${output}"

# --- password ---
cp "${GW_VENV}/../src/firestation_gateway/config.example.yaml" "${FSG_INSTALL_PATH}/config.yaml" 2>/dev/null ||
  "${FSG_INSTALL_PATH}/venv/bin/firestation-gw" --generate-config > "${FSG_INSTALL_PATH}/config.yaml"
output=$(fsg_web_password)
check "password set (non-interactive)" grep -q "password_hash: scrypt" "${FSG_INSTALL_PATH}/web.yaml"
check "password shown" grep -q "Passwort der Weboberfläche" <<< "${output}"
check "web.yaml only readable by owner" test "$(stat -c %a "${FSG_INSTALL_PATH}/web.yaml")" = "600"
hash="$(grep "password_hash" "${FSG_INSTALL_PATH}/web.yaml")"
output=$(fsg_web_password)
check "update (non-interactive): password kept" test "$(grep "password_hash" "${FSG_INSTALL_PATH}/web.yaml")" = "${hash}"
check "update (non-interactive): no new password shown" not grep -q "Passwort der Weboberfläche" <<< "${output}"

# --- migration of version 1 ---
cp "${GW_VENV}/../tests/data/config_v1.yaml" "${FSG_INSTALL_PATH}/config.yaml"
check "v1 detected" fsg_config_is_v1 "${FSG_INSTALL_PATH}/config.yaml"
fsg_offer_migration "${FSG_INSTALL_PATH}/config.yaml" > /dev/null
check "converted to v2" not fsg_config_is_v1 "${FSG_INSTALL_PATH}/config.yaml"
check "tokens moved to secrets.yaml" grep -q "tetracontrol_token" "${FSG_INSTALL_PATH}/secrets.yaml"
check "converted config is valid" "${FSG_INSTALL_PATH}/venv/bin/firestation-gw" --check-config --config "${FSG_INSTALL_PATH}/config.yaml"

# --- check before an update: the installed gateway must not be touched ---
export FSG_TMP_DIR="${TMP}/check"
mkdir -p "${FSG_TMP_DIR}"
# [pip exit code]: fsg_check_update with a fake venv (instead of PyPI), in
# a subshell; output in ${TMP}/update-output
check_update() {
  local pip_rc="${1:-0}"
  rm -f "${TMP}/calls" "${TMP}/pip-calls"
  touch "${TMP}/calls" "${TMP}/pip-calls"
  (
    fsg_create_venv() {
      new_install "${1%/venv}"
      printf '#!/bin/bash\necho "pip $*" >> "%s"\nexit %s\n' \
        "${TMP}/pip-calls" "${pip_rc}" > "$1/bin/pip"
      chmod +x "$1/bin/pip"
    }
    fsg_check_update "${TMP}/new.whl"
  ) > "${TMP}/update-output" 2>&1
}
new_install "${TMP}/installed" old
load "${TMP}/installed"
cp "${GW_VENV}/../tests/data/config_v1.yaml" "${FSG_INSTALL_PATH}/config.yaml"
check "update check: valid configuration" check_update
check "update check: new version installed for the check" grep -q "^pip install .*new.whl" "${TMP}/pip-calls"
check "update check: temporary files removed" test -z "$(ls -A "${FSG_TMP_DIR}")"
check "update check: no service stopped" not grep -q "systemctl" "${TMP}/calls"

sed -i 's/dest: .*/dest: 0123456/' "${FSG_INSTALL_PATH}/config.yaml"
sum="$(sha256sum "${FSG_INSTALL_PATH}/config.yaml")"
check "update check: invalid configuration refused" not check_update
check "update check: error shown" grep -q "RWM_alarm.dest" "${TMP}/update-output"
check "update check: hint about missing quotes" grep -q "INFO.*Anführungszeichen" "${TMP}/update-output"
check "update check: configuration not changed" test "$(sha256sum "${FSG_INSTALL_PATH}/config.yaml")" = "${sum}"
check "update check: temporary files removed after an error" test -z "$(ls -A "${FSG_TMP_DIR}")"

sed -i 's/dest: .*/dest: "12a"/' "${FSG_INSTALL_PATH}/config.yaml"
check "update check: other error refused" not check_update
check "update check: no hint about quotes then" not grep -q "Anführungszeichen" "${TMP}/update-output"

cp "${GW_VENV}/../tests/data/config_v1.yaml" "${FSG_INSTALL_PATH}/config.yaml"
check "update check: refused if the new version cannot be installed" not check_update 1

rm -rf "${TMP}/installed/venv"
check "update check: skipped without installed version" check_update
check "update check: nothing installed then" test ! -s "${TMP}/pip-calls"

line_of() { grep -n -- "$1" "${SCRIPTS_DIR}/installFSG.sh" | head -1 | cut -d: -f1; }
before() { # <pattern> <pattern>: order in installFSG.sh
  local a b
  a="$(line_of "$1")"; b="$(line_of "$2")"
  [[ -n "${a}" && -n "${b}" && "${a}" -lt "${b}" ]]
}
check "installer: download before stopping the gateway" before "fsg_get_wheel " "systemctl stop"
check "installer: check before stopping the gateway" before "fsg_check_update " "systemctl stop"


# --- update with the old PHP front-end ---
new_install "${TMP}/oldweb"
load "${TMP}/oldweb"
confirm() { # <version> <answer>: 1 = Ja, 2 = Nein
  OPT_FORCE=0 fsg_confirm_old_web_removal "$1" <<< "$2" > "${TMP}/confirm-output" 2>&1
}
rm -rf "${TMP:?}/apache2" "${TMP:?}/sudoers"
check "old front-end: not found" not fsg_has_old_web
check "old front-end: no question without it" confirm 2.0.0 2
check "old front-end: no notice without it" test ! -s "${TMP}/confirm-output"
setup_apache
check "old front-end: found" fsg_has_old_web
check "old front-end: no question before 2.0.0" confirm 1.0.1 2
check "old front-end: 2.0.0 accepted" confirm 2.0.0 1
check "old front-end: notice shown" grep -q "nicht mehr kompatibel" "${TMP}/confirm-output"
check "old front-end: release candidate refused" not confirm 2.0.0rc1 2
check "old front-end: no answer is not a yes" not confirm 2.0.0 ""
check "old front-end: question alone removes nothing" fsg_has_old_web

# the complete installer up to the question, 1.0.1 installed
printf '#!/bin/bash\necho 1.0.1\n' > "${TMP}/oldweb/venv/bin/python3"
mkdir -p "${TMP}/hub-stubs"
cat > "${TMP}/hub-stubs/curl" <<EOF
#!/bin/bash
echo "\$*" >> "${TMP}/curl-calls"
url="\${!#}"
case "\${url}" in
  */latest_version) echo 2.0.0 ;;
  */scripts/main/*) cat "${SCRIPTS_DIR}/\${url#*/scripts/main/}" ;;
  *) exit 22 ;;
esac
EOF
chmod +x "${TMP}/hub-stubs/curl"
: > "${TMP}/calls"
: > "${TMP}/curl-calls"
run_installer() { # answers: update yes, remove the old front-end no
  printf '1\n2\n' | env -u FSG_REF -u FSG_WHEEL -u OPT_FORCE \
    SUDO_USER="$(id -un)" PATH="${TMP}/hub-stubs:${PATH}" \
    bash "${SCRIPTS_DIR}/installFSG.sh" > "${TMP}/installer-output" 2>&1
}
# without the question the installer would go on: do not run it then
if declare -F fsg_confirm_old_web_removal > /dev/null; then
  check "installer: ends without error if refused" run_installer
  check "installer: says that nothing was changed" grep -q "Es wurde nichts verändert" "${TMP}/installer-output"
  check "installer: nothing downloaded if refused" not grep -q "/releases/" "${TMP}/curl-calls"
  check "installer: no system command if refused" test ! -s "${TMP}/calls"
  check "installer: old front-end kept if refused" fsg_has_old_web
fi
new_install "${TMP}/oldweb"

# after the update, independent of the answer to the web front-end
web_unit="${TMP:?}/systemd/firestation-gateway-web.service"
rm -f "${web_unit:?}"
: > "${TMP}/calls"
fsg_finish_web_update > /dev/null
check "after update: old front-end removed" not fsg_has_old_web
check "after update: no web service to restart" not grep -q "try-restart" "${TMP}/calls"
: > "${TMP}/calls"
touch "${web_unit}"
fsg_finish_web_update > /dev/null
check "after update: new front-end restarted" grep -q "systemctl try-restart firestation-gateway-web.service" "${TMP}/calls"
check "after update: foreign Apache not touched" not grep -q "apt-get purge" "${TMP}/calls"
setup_apache
new_install "${TMP}/oldweb" old
fsg_finish_web_update > /dev/null
check "after update to 1.0.x: old front-end kept" fsg_has_old_web
check "installer: question before the download" before "fsg_confirm_old_web_removal " "fsg_get_wheel "
check "installer: old front-end removed after the update" before "    install_fsg " "fsg_finish_web_update"

if [[ "${FAILED}" -ne 0 ]]; then
  echo "TESTS FAILED"
  exit 1
fi
echo "all tests passed"
