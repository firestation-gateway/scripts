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

### Complete installation in an Incus instance

`tests/incus/run.sh` runs the install command above unchanged as user
`pi` in a fresh Debian 12 instance (like Raspberry Pi OS Lite Bookworm)
and checks the result: services, configuration, polkit rule, login to the
web front-end, a simulated alarm, start/stop/restart from the web
front-end, reload. Then it runs the install command again (update) and
checks that configuration, certificate and function are kept.

Requests to GitHub are answered from local files in the instance, so the
committed state (HEAD) of this repository and a wheel built from the
committed state of the gateway repository are tested, nothing has to be
pushed.

```sh
tests/incus/run.sh [--vm] [--keep] [--no-update] [--image images:debian/12] [<gateway repository>]
```

Needs `incus` (user in group `incus-admin`), `git`, `python3` with `pip`
and internet access in the instance (Debian packages, PyPI). On an arm64
host (e.g. a Raspberry Pi 4 with 64-bit OS) the instance is arm64 too.
