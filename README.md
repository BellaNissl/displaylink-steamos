# DisplayLink on the Steam Machine (SteamOS 3.8, Fremont)

Self-repairing evdi + DisplayLink setup for a StarTech `129N-USBC-KVM-DOCK`
(USB-C/DisplayLink only, no DP Alt-Mode). Desktop Mode only - DisplayLink
(evdi virtual displays) is not supported in Gaming Mode/gamescope.

Survives every SteamOS update automatically: the driver rebuilds itself on
first boot after any update changes the kernel.

## Why this exists

SteamOS's root filesystem (`/usr`, where a normal package install would
live) gets fully replaced on every OS update. A `dkms`/`pacman`-installed
driver disappears on next boot after any update. This setup instead:

- builds the driver in a disposable **podman container** (never touches the
  host's package state, `/usr`, or `steamos-readonly`)
- caches the built artifacts on **`/home`** (a separate, always-persistent
  partition - never touched by an OS update)
- triggers via a plain **systemd service** in `/etc/systemd/system/`, which
  SteamOS's own update mechanism already preserves by default (confirmed by
  reading `/usr/lib/rauc/atomic-update-keep.conf` on the live system)

Every boot, `displaylink-repair.service` checks whether the running
kernel's `evdi.ko` already exists in the artifact store. If yes: loads it,
done in milliseconds. If no (i.e. right after an OS update swapped the
kernel): rebuilds it via the container first, then loads it. Old kernel
versions' artifacts are never deleted, so an A/B rollback still has a
working module too.

## Layout

```
Containerfile         build sandbox image (Arch + SteamOS/Holo repos, no keyring needed - see below)
build.sh               runs INSIDE the container: builds evdi.ko + libevdi, stages the DisplayLink payload
repair.sh               runs as root on the HOST via the repair.service: load-or-build, never installs anything on the host
bootstrap.sh            one-time root setup: creates the artifact store, installs units + sudoers rule, does the first build
staging/                the systemd units + sudoers fragment bootstrap.sh installs
src/                    vendor source archives (gitignored, see "Getting the source archives" below) + VERSIONS (hashes/provenance, tracked)
```

Runtime locations on the host (outside this repo):
- `/home/.displaylink/store/` - the artifact store (evdi.ko per kernel, libevdi, DisplayLinkManager + firmware)
- `/home/.displaylink/containers-storage/` - podman's storage (redirected off `/var`, see below)
- `/etc/systemd/system/{displaylink-repair,displaylink}.service`
- `/etc/sudoers.d/zzz-displaylink-repair` - narrowly scoped, see comment in the file for why

## Assumes the `deck` user

This repo lives at `/home/deck/displaylink-build` and hardcodes that
username/path in several places - it is **not** written to be portable to a
different account name:

- `staging/sudoers.d/zzz-displaylink-repair` - the `deck ALL=(root)
  NOPASSWD: ...` line names `deck` explicitly
- `staging/etc/systemd/system/displaylink-repair.service` - `ExecStart`
  points at `/home/deck/displaylink-build/repair.sh`
- `bootstrap.sh` and `repair.sh` - both set `BUILD=/home/deck/displaylink-build`

Renaming the account (e.g. via the KDE "Users" settings page, which is a
real `accounts-daemon`-backed rename, not just a display-name change) would
break the repair path silently - the sudoers rule would no longer apply to
the renamed account, and the systemd unit's `ExecStart` would point at a
path that no longer exists. SteamOS also isn't built to expect the default
`deck` account being renamed at all (Gaming Mode autologin targets it by
name), so this is a fairly deep assumption, not one specific to this repo.

If you ever do rename the account, update the three files above (and
re-run `bootstrap.sh`) to match.

## Getting the source archives

Not committed (large vendor binaries, gitignored). To reconstruct:

1. **`displaylink-driver-6.3.0-48.zip`** - manual download, EULA click-through:
   https://www.synaptics.com/products/displaylink-graphics/downloads/ubuntu
   Verify against `src/VERSIONS` (sha256) once downloaded. Save to `src/`.

2. Extract the payload without running its install script:
   ```
   cd src
   unzip -o displaylink-driver-6.3.0-48.zip -d /tmp/dl-zip
   chmod +x /tmp/dl-zip/displaylink-driver-6.3.0-48.run
   mkdir -p /tmp/dl-extract
   /tmp/dl-zip/displaylink-driver-6.3.0-48.run --noexec --keep --target /tmp/dl-extract
   ```

3. **`evdi-vendor-1.14.15.tar.gz`** - the vendor-bundled evdi source (used
   instead of independently-fetched upstream evdi, to guarantee ABI/protocol
   match with the closed-source `DisplayLinkManager` binary - see git log /
   plan doc for why):
   ```
   tar xzf /tmp/dl-extract/evdi.tar.gz -C /tmp
   mkdir -p evdi-vendor-1.14.15
   cp -r /tmp/module evdi-vendor-1.14.15/module
   cp -r /tmp/library evdi-vendor-1.14.15/library
   tar czf evdi-vendor-1.14.15.tar.gz evdi-vendor-1.14.15
   rm -rf evdi-vendor-1.14.15
   ```

4. **`displaylink-6.3.0-48.tar.gz`** - just the pieces `build.sh` actually
   needs (x86_64 binary, firmware, license), pre-extracted so `build.sh`
   doesn't need to re-run the makeself installer on every rebuild:
   ```
   mkdir -p displaylink-6.3.0-48/x64 displaylink-6.3.0-48/firmware
   cp /tmp/dl-extract/x64-ubuntu-1604/DisplayLinkManager displaylink-6.3.0-48/x64/
   cp /tmp/dl-extract/x64-ubuntu-1604/libusb-1.0.so.0.3.0 displaylink-6.3.0-48/x64/
   cp /tmp/dl-extract/*.spkg displaylink-6.3.0-48/firmware/
   cp /tmp/dl-extract/LICENSE displaylink-6.3.0-48/
   tar czf displaylink-6.3.0-48.tar.gz displaylink-6.3.0-48
   rm -rf displaylink-6.3.0-48
   ```

## Install / re-install

```
sudo /home/deck/displaylink-build/bootstrap.sh
```

Idempotent - safe to re-run. Creates the artifact store and podman storage
dir under `/home/.displaylink/`, installs the systemd units, validates and
installs the sudoers fragment, then enables + starts both services (which
triggers the first build).

## Known gotchas (hit and fixed during initial setup - read before "fixing" these again)

- **`/var` is a dedicated 230MB partition on this machine**, nowhere near
  enough for podman's container storage or long-term artifact retention.
  Both `graphroot` (`/etc/containers/storage.conf`) and the artifact store
  live under `/home` instead, which has hundreds of GB free.
- **Podman storage driver is `vfs`, not `overlay`.** `/home`'s ext4 has
  casefold enabled (likely for Proton/Windows-style case-insensitive
  lookups) and the kernel's overlayfs unconditionally refuses to use a
  casefold-capable directory as a layer - confirmed via `dmesg`
  (`overlay: case-insensitive capable filesystem ... not supported`). Not
  fixable via mount options; `vfs` just doesn't need the feature.
- **`SigLevel = Optional TrustAll` for all five mirrored repos** in the
  Containerfile. Valve re-signs jupiter/holo/core/extra/multilib alike with
  their own CI key, not standard upstream Arch keys, so bootstrapping trust
  for a keyring package from scratch is a chicken-and-egg problem. Fine for
  a disposable build sandbox whose actual output is independently verified
  (vermagic check in `build.sh`).
- **`pacman -Syu --overwrite '*'`** in the Containerfile - Valve's pinned
  snapshot has different package splits than `archlinux:latest`'s base
  image (hit as a `gcc-libs`/`libubsan` conflict). Safe since every build
  starts from a clean base image.
- **Sudoers rule is named `zzz-displaylink-repair`**, not
  `displaylink-repair` - sudoers uses last-match-wins across
  `/etc/sudoers.d/*` in filename order, and SteamOS's default
  `/etc/sudoers.d/wheel` (`(ALL) ALL`) would otherwise silently shadow a
  narrower NOPASSWD rule that sorts before it.

## Verification

```
systemctl status displaylink-repair.service displaylink.service
journalctl -u displaylink-repair.service -u displaylink.service
systemd-analyze blame | grep displaylink   # should be single-digit ms in the normal (no-rebuild) case
sudo steamos-readonly status               # should always read "enabled" - this setup never touches it
```

To test the rebuild path without waiting for a real SteamOS update: move
the current kernel's directory out of
`/home/.displaylink/store/lib/modules/` and reboot.

## Uninstall

```
sudo systemctl disable --now displaylink.service displaylink-repair.service
sudo rm /etc/systemd/system/displaylink.service /etc/systemd/system/displaylink-repair.service
sudo rm /etc/sudoers.d/zzz-displaylink-repair
sudo rm -rf /home/.displaylink
```
