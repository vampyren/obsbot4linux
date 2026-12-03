#!/usr/bin/env bash
# Tests the start of build-appimage.sh, on a copy of the script in a temporary
# tree (the real dist/ and build folders are never touched): an SDK drop whose
# run-time file is the approved January one but whose libdev.so is not (as in
# OBSBOT's May drop) is refused before anything is built, and an older
# AppImage under the release name does not survive the failed build.
# Needs the approved January drop in sdk/old/ (read only); exits 77 without it.
set -uo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PKG=$(CDPATH= cd -- "$HERE/.." && pwd)
REPO=$(CDPATH= cd -- "$PKG/../.." && pwd)
soname=$(sed -n 's/^APPROVED_SDK_SONAME=//p' "$PKG/build-appimage.sh")
JAN="$REPO/sdk/old/libdev_v2.1.0_8/linux/x86_64-release/$soname"
[ -f "$JAN" ] || { echo "SKIP: the January SDK drop is not in sdk/old/"; exit 77; }
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

mkdir -p "$T/repo/qt/packaging" "$T/repo/dist" "$T/drop/linux/x86_64-release"
cp -- "$PKG/build-appimage.sh" "$PKG/appdir-lib.sh" "$T/repo/qt/packaging/"
cp -- "$JAN" "$T/drop/linux/x86_64-release/$soname"
printf 'not-the-january-libdev' > "$T/drop/linux/x86_64-release/libdev.so"
echo old > "$T/repo/dist/OBSBOT4Linux-x86_64.AppImage"
echo old > "$T/repo/dist/OBSBOT4Linux-x86_64-UNCHECKED.AppImage"

out=$(OBSBOT_SDK_ROOT="$T/drop" QMAKE=/nonexistent/qmake bash "$T/repo/qt/packaging/build-appimage.sh" 2>&1); rc=$?
[ $rc -ne 0 ] && [[ $out == *"/libdev.so is not the approved OBSBOT SDK build"* ]] &&
    [[ $out != *"using qmake"* ]] && [ ! -e "$T/repo/qt/build-appimage" ] &&
    ok "a drop with the approved run-time file but another libdev.so is refused before building" ||
    bad "libdev.so refusal" "rc=$rc $out"
[ ! -e "$T/repo/dist/OBSBOT4Linux-x86_64.AppImage" ] && [ ! -e "$T/repo/dist/OBSBOT4Linux-x86_64-UNCHECKED.AppImage" ] &&
    ok "an older AppImage under the release name is removed when the build stops early" ||
    bad "stale AppImage" "$(ls "$T/repo/dist")"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
