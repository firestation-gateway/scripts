#!/usr/bin/env bash
# Test of the complete installation in an Incus instance: from the install
# command of the README to the running gateway with web front-end.
#
# The instance answers requests to GitHub from local files (curl-shim), so
# the local, not yet pushed versions are tested:
#   - scripts:  committed state (HEAD) of this repository
#   - gateway:  wheel built from the committed state (HEAD) of the gateway
#               repository; app/fsg/latest_version is set to its version
#
# Steps: fresh Debian 12 instance (like Raspberry Pi OS Lite Bookworm) ->
# install command as user 'pi' -> checks (verify.sh) -> install command
# again (update) -> checks again -> test installation with FSG_REF and
# FSG_WHEEL (part of the update) -> checks again.
#
# Usage: tests/incus/run.sh [options] [<gateway repository>]
#   --image <image>  default: images:debian/12 (arm64 on a Pi/arm64 host)
#   --vm             virtual machine instead of a container
#   --keep           keep the instance (web front-end: https://<ip>:8080)
#   --no-update      skip the second installation (update)
#   --upgrade        upgrade test instead: 1.0.0 -> 1.0.1 -> current version
#                    (see upgrade.sh)
# Default gateway repository: ../firestation-gateway next to this one.

set -euo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_DIR="${SCRIPTS_DIR}/tests/incus"
IMAGE="images:debian/12"
VM=()
KEEP=0
UPDATE=1
UPGRADE=0
GW_REPO="${SCRIPTS_DIR}/../firestation-gateway"
NAME="fsg-install-test-$$"
INSTALL_CMD='sudo -E bash -c "$(curl -fsSL https://raw.githubusercontent.com/firestation-gateway/scripts/main/installFSG.sh)"'

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE="$2"; shift 2 ;;
    --vm) VM=(--vm); shift ;;
    --keep) KEEP=1; shift ;;
    --no-update) UPDATE=0; shift ;;
    --upgrade) UPGRADE=1; shift ;;
    -h | --help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) GW_REPO="$1"; shift ;;
  esac
done

step() { echo; echo "=== $* ==="; }
in_instance() { incus exec "${NAME}" -- "$@"; }

command -v incus > /dev/null || { echo "incus not found" >&2; exit 2; }
GW_REPO="$(cd "${GW_REPO}" && pwd)"
WORK="$(mktemp -d)"
cleanup() {
  local rc=$?
  rm -rf "${WORK}"
  if [[ "${KEEP}" -eq 1 ]]; then
    echo "Instance kept: ${NAME} (delete: incus delete -f ${NAME})"
  else
    incus delete -f "${NAME}" &> /dev/null || true
  fi
  exit "${rc}"
}
trap cleanup EXIT

step "Build wheel (${GW_REPO} @ $(git -C "${GW_REPO}" rev-parse --short HEAD))"
for repo in "${GW_REPO}" "${SCRIPTS_DIR}"; do
  if [[ -n "$(git -C "${repo}" status --porcelain --untracked-files=no)" ]]; then
    echo "Note: uncommitted changes in ${repo} are NOT tested."
  fi
done
mkdir -p "${WORK}/src" "${WORK}/dist"
git -C "${GW_REPO}" archive HEAD | tar -x -C "${WORK}/src"
python3 -m pip wheel -q --no-deps -w "${WORK}/dist" "${WORK}/src"
wheel="$(ls "${WORK}"/dist/firestation_gateway-*-py3-none-any.whl)"
version="$(basename "${wheel}" | cut -d- -f2)"
echo "${wheel##*/} (version ${version})"

step "Prepare fake GitHub"
raw="${WORK}/fakehub/raw/firestation-gateway/scripts/main"
release="${WORK}/fakehub/github/firestation-gateway/firestation-gateway/releases/download/${version}"
mkdir -p "${raw}" "${release}"
git -C "${SCRIPTS_DIR}" archive HEAD | tar -x -C "${raw}"
echo "${version}" > "${raw}/app/fsg/latest_version"
cp "${wheel}" "${release}/"
echo "scripts @ $(git -C "${SCRIPTS_DIR}" rev-parse --short HEAD)"
if [[ "${UPGRADE}" -eq 1 ]]; then
  # shellcheck source=tests/incus/upgrade.sh
  source "${TEST_DIR}/upgrade.sh"
  prepare_upgrade
fi

step "Launch ${IMAGE} as ${NAME}"
incus launch "${IMAGE}" "${NAME}" "${VM[@]}"
# the VM agent and the network need a moment
for _ in $(seq 120); do
  in_instance getent hosts deb.debian.org &> /dev/null && break
  sleep 1
done
in_instance systemctl is-system-running --wait || true

step "Provision (like Raspberry Pi OS Lite)"
incus file push -r -p "${WORK}/fakehub" "${NAME}/"
incus file push -p "${TEST_DIR}/curl-shim" "${TEST_DIR}/provision.sh" \
  "${TEST_DIR}/verify.sh" "${TEST_DIR}/verify_upgrade.sh" \
  "${NAME}/root/fsg-test/"
in_instance bash /root/fsg-test/provision.sh

install() { # <log file>: the install command of the README as user pi
  # OPT_FORCE=1 answers all questions with yes (passed on by sudo -E)
  in_instance su - pi -c "export OPT_FORCE=1; ${INSTALL_CMD}" 2>&1 |
    tee "$1"
  return "${PIPESTATUS[0]}"
}
install_answers() { # <log file> <answers>: numbers (1 = Ja, 2 = Nein)
  in_instance su - pi -c "printf '%s\\n' $2 | ${INSTALL_CMD}" 2>&1 |
    tee "$1"
  return "${PIPESTATUS[0]}"
}
password() { # <log file>: password shown by the installer
  sed 's/\x1b\[[0-9;]*m//g' "$1" |
    sed -n 's/.*Passwort der Weboberfläche: \([^ ]*\) .*/\1/p' | tail -1
}
verify() { # <password>
  incus exec "${NAME}" --env "FSG_WEB_PASSWORD=$1" -- bash /root/fsg-test/verify.sh
}

if [[ "${UPGRADE}" -eq 1 ]]; then
  upgrade_test
else
  step "Install: ${INSTALL_CMD}"
  install "${WORK}/install.log"
  step "Verify installation"
  pw="$(password "${WORK}/install.log")"
  [[ -n "${pw}" ]] || { echo "FAIL: no password in the output of the installer"; exit 1; }
  verify "${pw}"
fi

if [[ "${UPGRADE}" -eq 0 && "${UPDATE}" -eq 1 ]]; then
  step "Update: install command again"
  in_instance sh -c 'echo "# kept by update" >> /opt/firestation-gateway/config.yaml'
  cert="$(in_instance sha256sum /opt/firestation-gateway/web-cert.pem)"
  install "${WORK}/update.log"
  step "Verify update"
  in_instance grep -q "# kept by update" /opt/firestation-gateway/config.yaml ||
    { echo "FAIL: configuration not kept"; exit 1; }
  [[ "$(in_instance sha256sum /opt/firestation-gateway/web-cert.pem)" == "${cert}" ]] ||
    { echo "FAIL: certificate not kept"; exit 1; }
  echo "ok:   configuration and certificate kept"
  [[ -z "$(password "${WORK}/update.log")" ]] ||
    { echo "FAIL: update set a new password of the web front-end"; exit 1; }
  echo "ok:   password of the web front-end kept (login with the old one below)"
  verify "${pw}"

  step "Test installation: FSG_REF (branch) and FSG_WHEEL (local wheel)"
  # the scripts only on branch test/ref, no release to download: the
  # installer must use both overrides
  hub=/fakehub/raw/firestation-gateway/scripts
  in_instance mkdir -p "${hub}/test"
  in_instance mv "${hub}/main" "${hub}/test/ref"
  in_instance rm -rf /fakehub/github/firestation-gateway/firestation-gateway/releases
  incus file push "${wheel}" "${NAME}/tmp/"
  in_instance install -o pi -g pi -m 644 "/tmp/${wheel##*/}" "/home/pi/${wheel##*/}"
  test_cmd="${INSTALL_CMD/scripts\/main\//scripts/test/ref/}"
  in_instance su - pi -c \
    "export OPT_FORCE=1 FSG_REF=test/ref FSG_WHEEL=${wheel##*/}; ${test_cmd}" 2>&1 |
    tee "${WORK}/test-install.log"
  [[ "${PIPESTATUS[0]}" -eq 0 ]] || { echo "FAIL: test installation"; exit 1; }
  for text in "Installationsdateien von Branch test/ref" "lokales Paket ${wheel##*/}"; do
    grep -qF "${text}" "${WORK}/test-install.log" ||
      { echo "FAIL: '${text}' not in the output"; exit 1; }
  done
  echo "ok:   installed from branch test/ref with the local wheel"
  verify "${pw}"
fi

if [[ "${KEEP}" -eq 1 ]]; then
  ip="$(incus list "${NAME}" -c 4 -f csv | cut -d' ' -f1)"
  echo
  echo "Web front-end: https://${ip}:8080 (password: ${pw})"
fi
step "INSTALL TEST PASSED"
