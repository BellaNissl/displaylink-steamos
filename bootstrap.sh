#!/bin/bash
# One-time root setup. Run this once with sudo. Does NOT need to be run
# again after SteamOS updates - everything it installs lives on paths that
# survive updates (see the plan doc for why).

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "Run this with sudo." >&2
    exit 1
fi

BUILD=/home/deck/displaylink-build
STAGING="$BUILD/staging"
STORE=/home/.displaylink/store
PODMAN_GRAPHROOT=/home/.displaylink/containers-storage

# /var on this machine is a tiny dedicated 230MB partition - nowhere near
# enough for podman's container storage (an Arch base image alone is a few
# hundred MB unpacked) or, long-term, for retaining old-kernel artifacts for
# rollback support. /home has its own large, equally update-persistent
# partition, so both live there instead. See src/VERSIONS / plan doc for the
# full reasoning (discovered when the first build failed with ENOSPC).
rm -rf /var/lib/displaylink 2>/dev/null || true

echo "==> Creating persistent artifact store at $STORE"
install -d -o root -g root -m 755 "$STORE"/lib/modules "$STORE"/opt

echo "==> Redirecting podman's rootful storage off the tiny /var partition"
install -d -o root -g root -m 755 "$PODMAN_GRAPHROOT"
install -d -o root -g root -m 755 /etc/containers
cat > /etc/containers/storage.conf <<EOF
[storage]
driver = "vfs"
runroot = "/run/containers/storage"
graphroot = "$PODMAN_GRAPHROOT"
EOF
# driver = "vfs", not "overlay": /home has ext4 casefold enabled (SteamOS's
# doing, presumably for Windows/Proton-style case-insensitive lookups), and
# the kernel's overlayfs unconditionally refuses to use a casefold-capable
# directory as a layer (dmesg: "case-insensitive capable filesystem ... not
# supported") - confirmed via dmesg, not fixable via mount options. vfs
# doesn't need any special filesystem features, just costs more disk per
# build (irrelevant given 435GB free and infrequent builds).

echo "==> Installing systemd units"
install -m 644 "$STAGING/etc/systemd/system/displaylink-repair.service" /etc/systemd/system/
install -m 644 "$STAGING/etc/systemd/system/displaylink.service" /etc/systemd/system/
systemctl daemon-reload

echo "==> Validating and installing narrowly-scoped sudoers rule"
# Named zzz- so it sorts (and is evaluated) after /etc/sudoers.d/wheel's
# "(ALL) ALL" - sudoers uses last-match-wins, so a NOPASSWD rule that sorts
# earlier than a broader password-requiring rule gets silently shadowed.
if ! visudo -c -f "$STAGING/sudoers.d/zzz-displaylink-repair"; then
    echo "FATAL: sudoers fragment failed syntax check, not installing" >&2
    exit 1
fi
rm -f /etc/sudoers.d/displaylink-repair  # remove any earlier, mis-ordered install
install -m 0440 -o root -g root "$STAGING/sudoers.d/zzz-displaylink-repair" /etc/sudoers.d/zzz-displaylink-repair
if ! visudo -c; then
    echo "FATAL: combined sudoers check failed after install, rolling back" >&2
    rm -f /etc/sudoers.d/zzz-displaylink-repair
    exit 1
fi

echo "==> Enabling + starting displaylink-repair.service (first build - can take a few minutes)"
systemctl enable --now displaylink-repair.service

echo "==> Enabling + starting displaylink.service"
systemctl enable --now displaylink.service

echo "==> Done."
echo "    systemctl status displaylink-repair.service displaylink.service"
echo "    journalctl -u displaylink-repair.service -u displaylink.service"
