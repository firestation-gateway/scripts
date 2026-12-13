# shellcheck shell=bash
# Upgrade test (run.sh --upgrade), sourced by run.sh:
#   1. 1.0.0 with the released installer and the PHP web front-end
#   2. update to 1.0.1 with the released installer, web front-end
#      answered with "Nein": the installed one has to be kept
#   3. update to the current gateway with the current installer. The
#      configuration has IDs without quotes, like the example configuration
#      of 1.0.x: the installer has to refuse the update, 1.0.1 keeps running
#   4. IDs corrected, removal of the PHP web front-end answered with
#      "Nein": nothing may change
#   5. the same with "Ja", new web front-end "Nein": configuration converted
#      to version 2, PHP web front-end removed, no new one
#   6. installer again with the new web front-end, then all checks of
#      verify.sh

# released installer of 1.0.1 (scripts/main); used for 1.0.0 too, only
# latest_version differs
OLD_INSTALLER=4002eabf2661266a95f996b1352fdf53851141d9
OLD_VERSIONS=(1.0.0 1.0.1)
PHP_WEB_PATH=firestation-gateway/firestation-web/archive/refs/heads/main.tar.gz
RAW_DIR=fakehub/raw/firestation-gateway/scripts

# on the host: old releases, old installer and PHP web front-end
prepare_upgrade() {
  local v dir
  for v in "${OLD_VERSIONS[@]}"; do
    git -C "${GW_REPO}" rev-parse -q --verify "refs/tags/${v}" > /dev/null ||
      { echo "tag ${v} not found in ${GW_REPO}" >&2; exit 2; }
    dir="${WORK}/fakehub/github/firestation-gateway/firestation-gateway/releases/download/${v}"
    mkdir -p "${WORK}/src-${v}" "${dir}"
    git -C "${GW_REPO}" archive "refs/tags/${v}" | tar -x -C "${WORK}/src-${v}"
    python3 -m pip wheel -q --no-deps -w "${dir}" "${WORK}/src-${v}"
    [[ -f "${dir}/firestation_gateway-${v}-py3-none-any.whl" ]] ||
      { echo "wheel ${v} not built" >&2; exit 2; }
    echo "firestation_gateway-${v}-py3-none-any.whl"
  done
  cp -r "${WORK}/${RAW_DIR}/main" "${WORK}/${RAW_DIR}/new"
  mkdir -p "${WORK}/${RAW_DIR}/old"
  git -C "${SCRIPTS_DIR}" archive "${OLD_INSTALLER}" | tar -x -C "${WORK}/${RAW_DIR}/old"
  mkdir -p "${WORK}/fakehub/github/${PHP_WEB_PATH%/*}"
  curl -fsSL "https://github.com/${PHP_WEB_PATH}" \
    -o "${WORK}/fakehub/github/${PHP_WEB_PATH}"
  echo "installer of 1.0.x @ ${OLD_INSTALLER:0:7}, PHP web front-end (GitHub main)"
}

# <old|new> <version>: what scripts/main contains from now on
publish() {
  in_instance sh -c "cd /${RAW_DIR} && rm -rf main && cp -r $1 main &&
    echo $2 > main/app/fsg/latest_version"
}
verify_upgrade() { # <mode> <version>
  in_instance bash /root/fsg-test/verify_upgrade.sh "$@"
}
gateway_pid() {
  in_instance systemctl show --property MainPID --value firestation-gateway.service
}
# content, owner and mode of all files of the PHP web front-end
php_web_state() {
  in_instance sh -c "cd /opt/firestation-gateway/web &&
    find . -type f -exec sha256sum {} + | sort -k 2 &&
    find . -printf '%p %u %g %m\\n' | sort"
}
config_sum() { in_instance sha256sum /opt/firestation-gateway/config.yaml; }

upgrade_test() { # sets ${pw}
  local sum pid text web

  step "Install 1.0.0 (released installer)"
  # the old installer needs python3-venv, provision.sh removed it
  in_instance env DEBIAN_FRONTEND=noninteractive \
    apt-get install -y -qq python3-venv > /dev/null
  publish old 1.0.0
  install "${WORK}/install-1.0.0.log"
  # own values, IDs without quotes as in the example of 1.0.x
  in_instance sed -i \
    -e 's/dest: 0000000/dest: 1234567/' \
    -e 's/text: "F-RWM .*"/text: "F-RWM Upgradetest"/' \
    /opt/firestation-gateway/config.yaml
  in_instance systemctl restart firestation-gateway.service
  step "Verify 1.0.0"
  verify_upgrade old 1.0.0
  sum="$(config_sum)"
  # own setting of the web front-end
  in_instance sh -c \
    'echo "; kept by update" >> /opt/firestation-gateway/web/conf/config.ini'
  web="$(php_web_state)"

  step "Update 1.0.0 -> 1.0.1 (released installer), web front-end: Nein"
  publish old 1.0.1
  install_answers "${WORK}/install-1.0.1.log" "1 2"
  step "Verify 1.0.1"
  verify_upgrade old 1.0.1
  [[ "$(config_sum)" == "${sum}" ]] ||
    { echo "FAIL: configuration changed"; exit 1; }
  echo "ok:   configuration kept"
  [[ "$(php_web_state)" == "${web}" ]] ||
    { echo "FAIL: PHP web front-end changed"; exit 1; }
  echo "ok:   PHP web front-end kept (files, owner, mode)"
  in_instance sudo -u www-data test -r /opt/firestation-gateway/config.yaml \
    -a -w /opt/firestation-gateway/config.yaml ||
    { echo "FAIL: PHP web front-end cannot write the configuration"; exit 1; }
  echo "ok:   PHP web front-end can read and write the configuration"

  step "Update 1.0.1 -> ${version}, configuration with IDs without quotes"
  pid="$(gateway_pid)"
  publish new "${version}"
  if install "${WORK}/install-refused.log"; then
    echo "FAIL: update not refused"; exit 1
  fi
  step "Verify: update refused, 1.0.1 still running"
  for text in "events.RWM_alarm.dest" "Update abgebrochen" "Das Gateway läuft weiter"; do
    grep -qF "${text}" "${WORK}/install-refused.log" ||
      { echo "FAIL: '${text}' not in the output"; exit 1; }
    echo "ok:   output contains '${text}'"
  done
  [[ "$(config_sum)" == "${sum}" ]] ||
    { echo "FAIL: configuration changed"; exit 1; }
  echo "ok:   configuration kept"
  [[ "$(gateway_pid)" == "${pid}" ]] ||
    { echo "FAIL: gateway was stopped or restarted"; exit 1; }
  echo "ok:   gateway not interrupted (same process)"
  verify_upgrade old 1.0.1

  step "Correct the IDs, removal of the PHP web front-end: Nein"
  in_instance sed -i 's/dest: 1234567/dest: "1234567"/' \
    /opt/firestation-gateway/config.yaml
  sum="$(config_sum)"
  web="$(php_web_state)"
  install_answers "${WORK}/install-no.log" "1 2"
  for text in "nicht mehr kompatibel" "Es wurde nichts verändert"; do
    grep -qF "${text}" "${WORK}/install-no.log" ||
      { echo "FAIL: '${text}' not in the output"; exit 1; }
    echo "ok:   output contains '${text}'"
  done
  [[ "$(config_sum)" == "${sum}" && "$(php_web_state)" == "${web}" &&
    "$(gateway_pid)" == "${pid}" ]] ||
    { echo "FAIL: configuration, web front-end or gateway changed"; exit 1; }
  echo "ok:   configuration, PHP web front-end and gateway process unchanged"
  verify_upgrade old 1.0.1

  step "Update to ${version}, new web front-end: Nein"
  # update, remove the old front-end, convert the configuration: Ja
  install_answers "${WORK}/install-no-web.log" "1 1 1 2"
  verify_upgrade new "${version}"
  if in_instance curl -sk -o /dev/null https://localhost:8080/; then
    echo "FAIL: a web front-end still answers"; exit 1
  fi
  echo "ok:   no web front-end on port 8080"

  step "Installer again, with the new web front-end"
  install "${WORK}/install-new.log"
  pw="$(password "${WORK}/install-new.log")"
  [[ -n "${pw}" ]] || { echo "FAIL: no password in the output of the installer"; exit 1; }
  step "Verify ${version}"
  verify_upgrade new "${version}"
  verify "${pw}"
}
