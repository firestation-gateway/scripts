# scripts

Installation scripts of the Firestation Gateway.

## Installation / update

On a Raspberry Pi (Raspberry Pi OS), as user of the gateway:

```sh
sudo -E bash -c "$(curl -fsSL https://raw.githubusercontent.com/firestation-gateway/scripts/main/installFSG.sh)"
```

The script installs or updates firestation-gateway in
`/opt/firestation-gateway` and its systemd service, and optionally the
web front-end (`https://<host>.local:8080`, own service
`firestation-gateway-web`). On update, only the virtual environment is
replaced; the configuration, secrets, password of the web front-end and
the backups are kept. An old PHP web front-end (Apache) is removed.
A polkit rule (`/etc/polkit-1/rules.d/50-firestation-gateway.rules`)
allows the gateway user to start, stop and restart
`firestation-gateway.service` from the web front-end, nothing else.

## Tests

The functions of `app/fsg/fsg.func` can be tested without root, the
system commands are replaced by stubs:

```sh
tests/test_fsg.sh <path to a venv with firestation-gateway[web]>
```
