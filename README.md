**English** · **[Türkçe](README.tr.md)**

# timeshift-pacman-autosnap

A small Bash script that automatically takes a [Timeshift](https://github.com/linuxmint/timeshift) snapshot **before** every package operation performed with `pacman`, `yay` or `paru` on Arch Linux.

If an update breaks your system, you can roll back to the previous state through Timeshift. You don't have to back up manually before every operation.

## Table of contents

- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Settings](#settings)
- [Additional behavior](#additional-behavior)
- [Uninstallation](#uninstallation)
- [Troubleshooting](#troubleshooting)
- [Developer notes](#developer-notes)
- [License](#license)

## How it works

`yay` and `paru` always call `pacman` in the background to install packages. That's why a single pacman `PreTransaction` hook covers all three tools. The script installs this hook; the hook triggers a runner that executes before every transaction.

Installation creates these files:

| File | Description |
|---|---|
| `/usr/local/bin/timeshift-autosnap` | Script executed by the hook |
| `/etc/pacman.d/hooks/00-timeshift-autosnap.hook` | pacman hook |
| `/etc/timeshift-autosnap.conf` | Settings file (preserved on reinstall) |
| `/var/lib/timeshift-autosnap/` | State directory (last snapshot time, lock file) |

Because the files live under `/usr/local/bin` and `/etc/pacman.d/hooks`, they are not overwritten by package updates.

## Requirements

- Arch Linux (or an Arch-based distribution that uses pacman)
- `timeshift` installed and **configured** (a backup device must be selected)
- `sudo` privileges

If you haven't installed Timeshift yet:

```bash
sudo pacman -S timeshift
sudo timeshift-gtk          # Select the backup device and type (GUI)
```

or from the command line:

```bash
sudo timeshift --snapshot-device /dev/XXX --create
```

## Installation

```bash
git clone https://github.com/<user>/timeshift-yay-integration.git
cd timeshift-yay-integration
chmod +x timeshift-pacman-autosnap.sh

sudo ./timeshift-pacman-autosnap.sh install
```

The script requires root privileges; if needed, it re-runs itself with `sudo`.

### Trigger options

```bash
sudo ./timeshift-pacman-autosnap.sh install --trigger upgrade   # default
sudo ./timeshift-pacman-autosnap.sh install --trigger all
```

| Option | When is a snapshot taken? |
|---|---|
| `upgrade` (default) | Only during package upgrades (`-Syu`, upgrading with `-U`) |
| `all` | Upgrades, new package installs, and package removals |

During installation, a warning is shown if Timeshift is not configured, if the AUR `timeshift-autosnap` package is installed, or if another pacman hook that uses Timeshift is found.

## Usage

After installation, a snapshot is taken automatically before every `pacman -Syu`, `yay` and `paru` operation. Nothing else is required.

The script's commands:

```bash
sudo ./timeshift-pacman-autosnap.sh install [--trigger upgrade|all]
sudo ./timeshift-pacman-autosnap.sh uninstall [--purge]
     ./timeshift-pacman-autosnap.sh status
     ./timeshift-pacman-autosnap.sh help
```

After installation, the installed script is also available under its own name:

```bash
sudo timeshift-autosnap --force     # Take a snapshot manually, ignoring the wait/skip rules
```

### Skipping the snapshot for one operation

```bash
sudo env SKIP_AUTOSNAP=1 pacman -Syu
```

> **Note:** The form `sudo SKIP_AUTOSNAP=1 pacman -Syu` does not pass the environment variable under most sudo configurations. Using `env` is therefore more reliable.

### Checking status and logs

```bash
sudo ./timeshift-pacman-autosnap.sh status   # Files, triggers, settings and last snapshot
journalctl -t timeshift-autosnap             # Runner logs
sudo timeshift --list                        # All snapshots
```

When `status` is run as root, it also lists the snapshots created by the script.

## Settings

Settings are stored in `/etc/timeshift-autosnap.conf`. No extra step is needed after a change; it takes effect on the next pacman operation.

| Setting | Default | Description |
|---|---|---|
| `ENABLED` | `true` | Setting it to `false` turns automatic snapshots off completely. |
| `MAX_SNAPSHOTS` | `5` | Maximum number of snapshots created by the script. `0` means unlimited. |
| `MIN_INTERVAL_MINUTES` | `10` | A new snapshot is not taken until this many minutes have passed since the last one. `0` disables this check. |
| `ABORT_ON_FAIL` | `false` | If `true`, the pacman operation is aborted when a snapshot cannot be taken. If `false`, a warning is shown and the operation continues. |
| `TAGS` | `O` | Timeshift tag: `O` ondemand, `B` boot, `H` hourly, `D` daily, `W` weekly, `M` monthly. |
| `QUIET` | `true` | If `true`, rsync output is hidden. |

The settings file is preserved on reinstall. To reset it, delete the file and run `install` again.

## Additional behavior

- **One snapshot per session:** `yay` and `paru` call pacman several times during a single installation. For the same AUR helper session, the script takes a snapshot only on the first call.
- **Minimum interval:** Within `MIN_INTERVAL_MINUTES`, no new snapshot is taken for consecutive operations.
- **Locking:** `flock` is used to prevent two snapshots from being taken at the same time. The lock wait is at most 15 minutes.
- **Safe cleanup:** When deleting old snapshots, only records created by the script (tagged `[pacman-autosnap]`) are touched. Timeshift's own scheduled snapshots are not deleted.
- **Description:** Each snapshot gets a comment with the operation name and the first five packages, for example `[pacman-autosnap] yay öncesi: linux systemd mesa ... (+12)`.

## Uninstallation

```bash
sudo ./timeshift-pacman-autosnap.sh uninstall          # Removes the hook and runner, keeps the settings
sudo ./timeshift-pacman-autosnap.sh uninstall --purge  # Also deletes the settings file and state directory
```

Uninstalling does not delete snapshots that were already taken. You can view them with `sudo timeshift --list` and delete them manually with `sudo timeshift --delete`.

## Troubleshooting

**"Timeshift is not configured yet" warning**
No backup device has been selected. Configure it with `sudo timeshift-gtk`.

**Snapshot cannot be taken and the pacman operation stops**
If `ABORT_ON_FAIL=true`, the operation is aborted when a snapshot cannot be taken. To see the cause, check `journalctl -t timeshift-autosnap`. In an emergency you can skip the snapshot with `SKIP_AUTOSNAP=1` (see [Usage](#skipping-the-snapshot-for-one-operation)).

**Two snapshots are taken on every operation**
This happens if the AUR `timeshift-autosnap` package is also installed. Remove it:

```bash
sudo pacman -R timeshift-autosnap
```

**The hook is not running**
Use `status` to check that the files are in place. The hook file must be under `/etc/pacman.d/hooks/`. Also make sure the `timeshift` package is installed; the hook depends on it via `Depends = timeshift`.

**Restoring a snapshot**
To roll back:

```bash
sudo timeshift --list
sudo timeshift --restore
```

You may need to restart the system after a restore.

## Developer notes

- The `DESTDIR` environment variable is for testing only. It installs the files into a fake root and skips system checks:
  ```bash
  DESTDIR=$(mktemp -d) ./timeshift-pacman-autosnap.sh install
  ```
- The runner reads these environment variables: `TSA_CONFIG` (settings file path), `TSA_STATE_DIR` (state directory), `TSA_TIMESHIFT` (timeshift binary path).
- The script is written in Bash and uses `set -euo pipefail`.

## License

This project is licensed under the [GNU General Public License v3.0](https://www.gnu.org/licenses/gpl-3.0.html) (GPL-3.0). You are free to use, study, modify and distribute the software; however, distributed modified versions must also be distributed under the same license terms.
