#!/usr/bin/env bash
# make-floor.sh — build the Ubuntu 24.04 "floor" system floor-check.sh runs in.
#
# Usage: make-floor.sh DEST [DEB_DIR]
#
# Creates DEST/rootfs from the official Ubuntu Base 24.04.5 image plus the
# packages in packages.txt. Rootless: bubblewrap provides a fake root.
#   - The image is DEST/ubuntu-base-24.04.5-base-amd64.tar.gz if present,
#     otherwise downloaded (about 30 MB). Its SHA-256 is checked either way.
#   - Packages come from DEB_DIR when given (offline: e.g. the .deb files an
#     earlier floor kept in rootfs/var/cache/apt/archives; every .deb there is
#     installed except SKIP below), otherwise from the Ubuntu archive (network).
#   - Afterwards apt's package lists and index caches are deleted (re-downloadable);
#     the downloaded .deb files are kept so the floor can be rebuilt offline.
# Refuses to touch an existing DEST/rootfs.
set -euo pipefail
unset CDPATH                            # cd must not print or search: paths below are captured
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
IMAGE=ubuntu-base-24.04.5-base-amd64.tar.gz
IMAGE_URL=https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/$IMAGE
IMAGE_SHA256=e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86
# Packages that cannot be set up without real root (they chown files to other
# users), never needed by the check. man-db comes in with x11-apps.
SKIP=(man-db x11-apps)

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "usage: make-floor.sh DEST [DEB_DIR]" >&2; exit 2; }
command -v bwrap >/dev/null || { echo "error: bubblewrap (bwrap) is needed" >&2; exit 2; }
mkdir -p "$1"; DEST=$(cd -- "$1" && pwd); R="$DEST/rootfs"
DEBS=''; [ $# -eq 2 ] && DEBS=$(cd -- "$2" && pwd)
[ ! -e "$R" ] || { echo "error: $R already exists; move it away first" >&2; exit 2; }

if [ ! -f "$DEST/$IMAGE" ]; then
    echo ">> downloading $IMAGE"
    curl -fsSL -o "$DEST/$IMAGE.part" "$IMAGE_URL" ||
        { echo "error: could not download $IMAGE_URL" >&2; exit 1; }
    mv "$DEST/$IMAGE.part" "$DEST/$IMAGE"
fi
echo "$IMAGE_SHA256  $DEST/$IMAGE" | sha256sum -c --quiet - ||
    { echo "error: $DEST/$IMAGE is not the expected Ubuntu Base image" >&2; exit 1; }

mkdir "$R"
tar -xzf "$DEST/$IMAGE" -C "$R" --exclude='./dev/*'
# apt drops privileges to _apt, impossible under a one-user fake root.
echo 'APT::Sandbox::User "root";' > "$R/etc/apt/apt.conf.d/99sandbox"
# D-Bus (used by Qt) needs a machine id.
od -An -tx1 -N16 /dev/urandom | tr -d ' \n' > "$R/etc/machine-id"; echo >> "$R/etc/machine-id"

mapfile -t PKGS < <(sed 's/#.*//; /^[[:space:]]*$/d' "$HERE/packages.txt")
inroot() {
    local extra=(); [ -n "$DEBS" ] && extra=(--ro-bind "$DEBS" /srv)
    bwrap --unshare-user --uid 0 --gid 0 --unshare-pid --unshare-ipc --die-with-parent \
        --bind "$R" / --dev /dev --proc /proc --tmpfs /tmp --ro-bind /etc/resolv.conf /etc/resolv.conf \
        "${extra[@]}" --clearenv --setenv HOME /root --setenv LANG C.UTF-8 \
        --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin --setenv DEBIAN_FRONTEND noninteractive "$@"
}
# fontconfig-config's setup script fails once under the fake root (it cannot
# hand /usr/local/share/fonts to group "staff") and succeeds when run again,
# the directory then existing. One retry; the status check below is the judge.
finish_setup() {
    echo ">> package setup reported errors; configuring the rest once more"
    inroot dpkg --configure -a >> "$DEST/install.log" 2>&1 || true
}
if [ -n "$DEBS" ]; then
    files=()
    for f in "$DEBS"/*.deb; do
        [ -f "$f" ] || continue             # no match: the pattern itself
        n=${f##*/}; n=${n%%_*}; skip=0
        for s in "${SKIP[@]}"; do [ "$n" = "$s" ] && skip=1; done
        [ $skip -eq 1 ] || files+=("/srv/${f##*/}")
    done
    [ ${#files[@]} -gt 0 ] || { echo "error: no .deb files in $DEBS" >&2; exit 1; }
    echo ">> installing ${#files[@]} packages from $DEBS (offline)"
    inroot dpkg -i "${files[@]}" > "$DEST/install.log" 2>&1 || finish_setup
    cp -- "$DEBS"/*.deb "$R/var/cache/apt/archives/"
else
    echo ">> installing ${#PKGS[@]} packages from the Ubuntu archive"
    inroot apt-get update > "$DEST/install.log" 2>&1 || { echo "error: apt-get update failed; see $DEST/install.log" >&2; exit 1; }
    inroot apt-get install -y -q --no-install-recommends "${PKGS[@]}" >> "$DEST/install.log" 2>&1 || finish_setup
fi
# Every listed package must be fully installed.
missing=$(inroot dpkg-query -W -f '${Package} ${db:Status-Abbrev}\n' "${PKGS[@]}" 2>&1 | awk '$2 != "ii" { print }') || true
[ -z "$missing" ] || { echo "error: not fully installed:"; echo "$missing"; exit 1; } >&2

rm -rf -- "$R"/var/lib/apt/lists/* "$R"/var/cache/apt/*.bin
mkdir -p "$R/var/lib/apt/lists/partial"
echo ">> floor ready: $R ($(inroot sh -c '. /etc/os-release; echo $PRETTY_NAME'), $(inroot getconf GNU_LIBC_VERSION))"
