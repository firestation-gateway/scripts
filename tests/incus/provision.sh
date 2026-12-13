#!/usr/bin/env bash
# Runs as root in a fresh Debian 12 instance and makes it similar to
# Raspberry Pi OS Lite (Bookworm). python3-venv and polkitd are NOT
# installed on purpose: the installer has to install them.
# openssl cannot be removed: ca-certificates depends on it (and
# python3-venv on ca-certificates). Raspberry Pi OS Lite ships it as well.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
DIR="$(dirname "$0")"

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  sudo curl ca-certificates dbus python3 procps iproute2 \
  hostname > /dev/null
# stop polkitd first: removing the package does not stop the running
# daemon, which would not be like a system without polkit
systemctl stop polkit.service > /dev/null 2>&1 || true
apt-get purge -y -qq polkitd > /dev/null 2>&1 || true
# python3-venv may come with the image: remove it (as above)
apt-get purge -y -qq python3-venv 'python3.*-venv' > /dev/null 2>&1 || true

# like Raspberry Pi OS: user 'pi' with sudo without password, group gpio
groupadd -f gpio
id pi &> /dev/null || useradd -m -s /bin/bash -G sudo,gpio pi
echo 'pi ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/010_pi-nopasswd
chmod 440 /etc/sudoers.d/010_pi-nopasswd

# another unit: the web front-end must NOT be allowed to control it
cat > /etc/systemd/system/fsg-test-other.service <<'UNIT'
[Unit]
Description=Other service (firestation-gateway install test)

[Service]
ExecStart=/bin/sleep infinity

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now fsg-test-other.service

# GitHub is answered from /fakehub (see curl-shim)
install -m 755 "${DIR}/curl-shim" /usr/local/bin/curl
echo "provisioned"
