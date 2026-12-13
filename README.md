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
the backups are kept.

The old PHP web front-end (Apache) does not work with version 2.0.0 and
newer. Before anything is changed, the installer points this out and asks
whether to go on: with "Nein" the update ends and nothing is changed, with
"Ja" the old front-end is removed after the update, whether or not the new
one is installed.

Before an update, the new version is installed in a temporary directory
and checks the existing configuration. If it is invalid (e.g. IDs without
quotes from version 1.0.x) or the new version cannot be installed, the
update is aborted and the installed gateway keeps running.

A polkit rule (`/etc/polkit-1/rules.d/50-firestation-gateway.rules`)
allows the gateway user to start, stop and restart
`firestation-gateway.service` from the web front-end, nothing else.

### Test installation (before a release)

Two optional variables (passed on by `sudo -E`) install a version that is
not released yet:

- `FSG_REF`: branch of this repository to load the installer files and
  `app/fsg/latest_version` from (default `main`), e.g. `release/2.0.0`.
- `FSG_WHEEL`: local wheel to install instead of downloading the release,
  e.g. one built with `build-wheel.sh` and copied to the Pi.

```sh
export FSG_REF=release/2.0.0
sudo -E bash -c "$(curl -fsSL https://raw.githubusercontent.com/firestation-gateway/scripts/${FSG_REF}/installFSG.sh)"

FSG_WHEEL=firestation_gateway-2.0.0rc1-py3-none-any.whl \
  sudo -E bash -c "$(curl -fsSL https://raw.githubusercontent.com/firestation-gateway/scripts/main/installFSG.sh)"
```

With `FSG_REF` alone, the version named in `latest_version` of that branch
is downloaded from its GitHub (pre-)release, e.g. `2.0.0rc1`. The
installer marks such an installation with a warning.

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
checks that configuration, certificate and function are kept. Finally it
installs once more with `FSG_REF` and `FSG_WHEEL` (scripts only on a test
branch, no release to download).

Requests to GitHub are answered from local files in the instance, so the
committed state (HEAD) of this repository and a wheel built from the
committed state of the gateway repository are tested, nothing has to be
pushed.

```sh
tests/incus/run.sh [--vm] [--keep] [--no-update] [--image images:debian/12] [<gateway repository>]
```

With `--upgrade`, the upgrade from the released versions is tested instead:
1.0.0 and 1.0.1 (tags of the gateway repository) with the released
installer and the PHP web front-end, then the current version with the
current installer. The configuration contains IDs without quotes like the
example of 1.0.x, so the installer first has to refuse the update while
1.0.1 keeps running; after correcting them, the configuration is
converted and everything is checked as above.

Needs `incus` (user in group `incus-admin`), `git`, `python3` with `pip`
and internet access in the instance (Debian packages, PyPI). On an arm64
host (e.g. a Raspberry Pi 4 with 64-bit OS) the instance is arm64 too.
