#!/bin/bash
# Runs as root on the HOST (via displaylink-repair.service). Only ever LOADS
# a cached module in the normal case (fast, no network, no writes). Only
# BUILDS (via the podman container) when the running kernel has no matching
# artifact yet in the store - i.e. right after a SteamOS update swapped the
# kernel out from under us. Never touches steamos-readonly, never installs
# packages on the host, never deletes older per-kernel artifacts (needed for
# A/B rollback to still work).

set -euo pipefail

KVER="$(uname -r)"
STORE=/home/.displaylink/store
BUILD=/home/deck/displaylink-build

log() { echo "[$(date -Is)] $*"; }

if [[ ! -f "$STORE/lib/modules/$KVER/evdi.ko" ]]; then
    log "No evdi.ko for $KVER in $STORE, building via container..."

    podman image exists localhost/displaylink-build:latest \
        || podman build -t localhost/displaylink-build:latest "$BUILD"

    podman run --rm \
        -v "$BUILD":/work:ro \
        -v "$STORE":/store \
        localhost/displaylink-build:latest \
        /work/build.sh "$KVER"

    log "Build complete for $KVER"
else
    log "evdi.ko for $KVER already present in $STORE, skipping build"
fi

depmod -b "$STORE" "$KVER"
modprobe -d "$STORE" evdi
log "evdi loaded for $KVER"
