#!/bin/bash
# Runs INSIDE the build container (see repair.sh / Containerfile). Builds
# evdi.ko + libevdi for a specific kernel version and stages the DisplayLink
# vendor payload, writing everything into /store (bind-mounted from the
# host's /home/.displaylink/store). Never runs on the host, never touches /usr
# on the host, never invoked without an explicit missing-artifact check by
# repair.sh.
#
# Usage: build.sh <KVER>

set -euo pipefail

KVER="${1:?usage: build.sh <KVER>}"
SRC=/work/src
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

echo "==> Building for kernel $KVER"

# --- 1. Resolve and install matching kernel headers ------------------------
#
# Package names look like linux-neptune-<code>-headers, where <code> is the
# short branch code embedded in the kernel release string
# (e.g. "...-neptune-616-g<hash>" -> "616"). Never guess a different
# kernel's headers if resolution fails - abort loudly instead (a silently
# wrong module is worse than a failed build here, since a wrong module is a
# black screen with no obvious cause).

HEADER_PKG=""
if [[ "$KVER" =~ neptune-([0-9]+)- ]]; then
    CANDIDATE="linux-neptune-${BASH_REMATCH[1]}-headers"
    if pacman -Si "$CANDIDATE" >/dev/null 2>&1; then
        HEADER_PKG="$CANDIDATE"
    fi
fi

if [[ -z "$HEADER_PKG" ]]; then
    echo "==> Direct header package name not resolvable/available, searching..."
    # Match on the dotted kernel version prefix (e.g. "6.16") among available
    # linux-neptune-*-headers packages.
    KVER_PREFIX="$(echo "$KVER" | grep -oP '^[0-9]+\.[0-9]+')"
    HEADER_PKG="$(pacman -Ss 'linux-neptune-.*-headers' | \
        grep -B1 "^\S* $KVER_PREFIX\." | \
        grep -oP '^\S+/\K\S+(?=-headers)' | head -1)-headers" || true
    if [[ -z "$HEADER_PKG" || "$HEADER_PKG" == "-headers" ]]; then
        echo "FATAL: could not resolve a headers package for kernel $KVER" >&2
        echo "Available linux-neptune-*-headers packages:" >&2
        pacman -Ss 'linux-neptune-.*-headers' >&2
        exit 1
    fi
fi

echo "==> Installing $HEADER_PKG"
pacman -Sy --noconfirm "$HEADER_PKG"

BUILD_DIR="/usr/lib/modules/$KVER/build"
if [[ ! -e "$BUILD_DIR" ]]; then
    echo "FATAL: $HEADER_PKG did not provide $BUILD_DIR as expected" >&2
    echo "Actual contents of /usr/lib/modules:" >&2
    ls -la /usr/lib/modules >&2
    exit 1
fi

# --- 2. Build evdi.ko + libevdi from the vendor-bundled source -------------
# (vendor-bundled, not upstream latest - see /work/src/VERSIONS for why)

tar xzf "$SRC/evdi-vendor-1.14.15.tar.gz" -C "$SCRATCH"
EVDI_SRC="$SCRATCH/evdi-vendor-1.14.15"

echo "==> Building evdi.ko"
make -C "$BUILD_DIR" M="$EVDI_SRC/module" modules

MODULE_OUT="$EVDI_SRC/module/evdi.ko"
if [[ ! -f "$MODULE_OUT" ]]; then
    echo "FATAL: evdi.ko was not produced" >&2
    exit 1
fi

echo "==> Verifying vermagic matches $KVER"
VERMAGIC="$(modinfo -F vermagic "$MODULE_OUT" | awk '{print $1}')"
if [[ "$VERMAGIC" != "$KVER" ]]; then
    echo "FATAL: built module vermagic '$VERMAGIC' does not match target kernel '$KVER'" >&2
    exit 1
fi

echo "==> Building libevdi"
make -C "$EVDI_SRC/library"

# --- 3. Stage everything into /store ----------------------------------------

install -d "/store/lib/modules/$KVER"
install -m 644 "$MODULE_OUT" "/store/lib/modules/$KVER/evdi.ko"

install -d /store/lib
cp -P "$EVDI_SRC"/library/libevdi.so* /store/lib/

DL_SCRATCH="$SCRATCH/displaylink"
mkdir -p "$DL_SCRATCH"
tar xzf "$SRC/displaylink-6.3.0-48.tar.gz" -C "$DL_SCRATCH"
DL_PAYLOAD="$DL_SCRATCH/displaylink-6.3.0-48"

install -d /store/opt
install -m 755 "$DL_PAYLOAD/x64/DisplayLinkManager" /store/opt/DisplayLinkManager
install -m 755 "$DL_PAYLOAD/x64/libusb-1.0.so.0.3.0" /store/lib/libusb-1.0.so.0.3.0
install -m 644 "$DL_PAYLOAD"/firmware/*.spkg /store/opt/
install -m 644 "$DL_PAYLOAD/LICENSE" /store/opt/LICENSE.displaylink

echo "==> Build for $KVER complete:"
find "/store/lib/modules/$KVER" /store/lib /store/opt -maxdepth 1 -type f
