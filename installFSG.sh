#!/usr/bin/env bash

# Copyright (c) 2026 firestation-gateway
# License: MIT | https://raw.githubusercontent.com/firestation-gateway/scripts/main/LICENSE

# Optional (pass them with sudo -E):
#   FSG_REF    branch of this repository to load the installer files and
#              latest_version from (default: main), e.g. release/2.0.0
#   FSG_WHEEL  local wheel to install instead of the latest release
FSG_REF="${FSG_REF:-main}"
source <(curl -H "Cache-Control: no-cache" -fsSL "https://raw.githubusercontent.com/firestation-gateway/scripts/${FSG_REF}/misc/core.func")
source <(curl -H "Cache-Control: no-cache" -fsSL "https://raw.githubusercontent.com/firestation-gateway/scripts/${FSG_REF}/app/fsg/fsg.func")


set -e

exit_with_error() {
    out_err "Es ist ein FEHLER aufgetreten. Installation ist evtl. unvollständig!"
}
trap exit_with_error ERR

core_load

FSG_USER=$SUDO_USER



echo -e "${YELLOW}${BOLD}##################################${RESET}"
echo -e "${YELLOW}${BOLD}# Installing firestation-gateway #${RESET}"
echo -e "${YELLOW}${BOLD}##################################${RESET}"

if [[ "${FSG_REF}" != "main" ]]; then
    out_warn "Test-Installation: Installationsdateien von Branch ${FSG_REF}"
fi
if [[ -n "${FSG_WHEEL}" ]]; then
    out_warn "Test-Installation: lokales Paket ${FSG_WHEEL}"
    wheel_source="lokales Paket"
else
    wheel_source="kann heruntergeladen werden"
fi

latest_version=$(fsg_install_version)
version=$(fsg_version)
ask_rc=1
if [[ -n "${version}" ]]; then

    echo -e "Installierte Version: ${BOLD}${version}${RESET}"
    echo -e "Neuste Version:       ${GREEN}${BOLD}${latest_version}${RESET} (${wheel_source})"
    echo
    ask "Soll firestation-gateway aktualisiert werden?"
fi

if [[ "$ask_rc" -eq 1 ]]; then
    # before anything is changed
    if ! fsg_confirm_old_web_removal "${latest_version}"; then
        out
        out_info "Update abgebrochen. Es wurde nichts verändert."
        exit 0
    fi

    if [[ -z "${FSG_WHEEL}" ]]; then
        out_info "Download firestation-gateway (version: ${latest_version})..."
    fi
    wheel_path=$(fsg_get_wheel /tmp ${latest_version})

    # the installed gateway only stops if the update will work
    if ! fsg_check_update "${wheel_path}"; then
        fsg_update_refused "${version}"
        exit 1
    fi

    # try stop running firestation-gateway
    systemctl stop "$FSG_SYSTEMD_SERVICE" &>/dev/null && true

    install_fsg ${wheel_path}
    fsg_finish_web_update
fi

echo
echo -e "${YELLOW}${BOLD}##################################${RESET}"
echo -e "${YELLOW}${BOLD}#     Installing Webfrontend     #${RESET}"
echo -e "${YELLOW}${BOLD}##################################${RESET}"
echo
ask "Soll firestation-gateway Webfrontend installiert werden?"
if [[ "$ask_rc" -eq 0 ]]; then
    exit 0
fi
install_fsg_web

echo
