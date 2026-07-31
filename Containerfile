# Build sandbox for evdi.ko + libevdi, targeting the exact SteamOS/Holo repos
# used by the host (see /etc/pacman.conf on the Steam Machine). Kernel headers
# are NOT baked in here since they vary per $KVER - build.sh installs them at
# build time. This image never touches the host filesystem outside of the
# bind-mounted /work and /store directories.

FROM archlinux:latest

# Replace the base image's vanilla Arch repos with the host's exact SteamOS
# repos, so package resolution (esp. linux-neptune-*-headers, which only
# exist on Valve's mirror) matches what's actually available on the host.
#
# SigLevel = Optional TrustAll (global, not per-repo): every one of Valve's
# mirrored repos here - jupiter/holo/core/extra/multilib alike - turns out to
# be re-signed by Valve's own "GitLab CI Package Builder" key, not the
# standard upstream Arch master keys archlinux:latest's archlinux-keyring
# trusts out of the box. Bootstrapping trust for that key from scratch inside
# a throwaway container is unnecessary complexity for a build-only sandbox
# whose actual output (evdi.ko) is independently verified via the vermagic
# check in build.sh, not via package signatures - matches the spec's
# pre-approved fallback for exactly this situation.
RUN cat > /etc/pacman.conf <<'EOF'
[options]
Architecture = auto
SigLevel = Optional TrustAll
LocalFileSigLevel = Optional
ParallelDownloads = 10

[jupiter-3.8.1x]
Server = https://steamdeck-packages.steamos.cloud/archlinux-mirror/$repo/os/$arch

[holo-3.8.1x]
Server = https://steamdeck-packages.steamos.cloud/archlinux-mirror/$repo/os/$arch

[core-3.8.1x]
Server = https://steamdeck-packages.steamos.cloud/archlinux-mirror/$repo/os/$arch

[extra-3.8.1x]
Server = https://steamdeck-packages.steamos.cloud/archlinux-mirror/$repo/os/$arch

[multilib-3.8.1x]
Server = https://steamdeck-packages.steamos.cloud/archlinux-mirror/$repo/os/$arch
EOF

# Build toolchain for evdi (a plain kbuild kernel module + a small userspace
# lib) - no dkms, no makepkg/AUR involved per the revised architecture.
#
# --overwrite '*': Valve's pinned repo snapshot has different package splits
# than what's baked into the archlinux:latest base image (e.g. gcc-libs vs
# libubsan file ownership conflicts on a plain -Syu). Safe here since this is
# a disposable, from-scratch build sandbox - every build starts clean from
# FROM archlinux:latest, there's no persistent state to corrupt.
RUN pacman -Syu --noconfirm --overwrite '*' \
    gcc make patch binutils pkgconf libelf libdrm bc perl python cpio kmod \
    git wget curl unzip tar xz gzip sed gawk coreutils which \
    && pacman -Scc --noconfirm

WORKDIR /work
