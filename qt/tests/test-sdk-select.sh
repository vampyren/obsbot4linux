#!/usr/bin/env bash
# Tests qt/cmake/ObsbotSdk.cmake (which OBSBOT SDK a source build uses) and the
# repo-root launcher's matching LD_LIBRARY_PATH, with stand-in SDK drops: no
# Qt, no real SDK, no compiler. Usage: test-sdk-select.sh [CMAKE]
set -uo pipefail

CMAKE=${1:-cmake}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODULE="$HERE/../cmake/ObsbotSdk.cmake"
LAUNCHER="$HERE/../../obsbot4linux"
REAL_PIN="$HERE/../packaging/build-appimage.sh"
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

# Stand-in drops: "january" holds the pinned bytes, "may" other bytes.
drop() { mkdir -p "$T/$1/linux/x86_64-release" "$T/$1/include"; printf '%s' "$2" > "$T/$1/linux/x86_64-release/libdev.so"; }
drop january "january-bytes"
drop may "may-bytes"
drop jan-copy "january-bytes"
PIN_SHA=$(printf '%s' january-bytes | sha256sum | cut -d' ' -f1)
printf '#!/bin/sh\nAPPROVED_SDK_SONAME=libdev.so.1.0.3\nAPPROVED_SDK_SHA256=%s\n' "$PIN_SHA" > "$T/pin.sh"
mkdir -p "$T/proj"
cat > "$T/proj/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.21)
project(sdk_select_test NONE)
include("$MODULE")
file(WRITE "\${CMAKE_BINARY_DIR}/sdk_lib.txt" "\${SDK_LIB}")
EOF

# conf NAME DEFAULT_ROOT PIN_FILE [extra -D...]: configure; sets rc and out
# (whitespace collapsed).
conf() {
    local name=$1 def=$2 pin=$3; shift 3
    out=$("$CMAKE" -S "$T/proj" -B "$T/b-$name" -DOBSBOT_SDK_DEFAULT_ROOT="$def" -DOBSBOT_SDK_PIN_FILE="$pin" "$@" 2>&1); rc=$?
    out=$(printf '%s' "$out" | tr -s ' \n' '  ')   # CMake wraps long messages
}

conf default "$T/january" "$T/pin.sh"
[ $rc -eq 0 ] && [[ $out == *"OBSBOT SDK: the January 2026 build the releases ship ($T/january)"* ]] &&
    [ "$(cat "$T/b-default/sdk_lib.txt")" = "$T/january/linux/x86_64-release" ] && [[ $out != *Warning* ]] &&
    ok "by default the January drop is used, and said so" || bad "default" "rc=$rc $out"

conf may "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/may"
[ $rc -eq 0 ] && [[ $out == *"is not the January 2026 build the releases ship"* ]] && [[ $out == *"-DSDK_ROOT=$T/january"* ]] &&
    [ "$(cat "$T/b-may/sdk_lib.txt")" = "$T/may/linux/x86_64-release" ] &&
    ok "an explicit other drop (May) is used, with a warning naming the release default" || bad "override" "rc=$rc $out"

conf jancopy "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/jan-copy"
[ $rc -eq 0 ] && [[ $out == *"OBSBOT SDK: the January 2026 build the releases ship ($T/jan-copy)"* ]] && [[ $out != *Warning* ]] &&
    ok "an explicit copy of the January drop elsewhere is recognised" || bad "january copy" "rc=$rc $out"

conf missing "$T/no-such-drop" "$T/pin.sh"
[ $rc -ne 0 ] && [[ $out == *"The January 2026 OBSBOT SDK (the one the releases ship) was not found."* ]] &&
    [[ $out == *"$T/no-such-drop/linux/x86_64-release/libdev.so"* ]] && [[ $out == *"-DSDK_ROOT="* ]] &&
    ok "a missing January drop stops with where to put it and how to choose another" || bad "missing default" "rc=$rc $out"

conf wrongbytes "$T/may" "$T/pin.sh"
[ $rc -ne 0 ] && [[ $out == *"is not the January 2026 build"* ]] && [[ $out == *"expected sha256 $PIN_SHA"* ]] &&
    ok "other bytes in the default location stop the configure" || bad "wrong bytes at default" "rc=$rc $out"

conf missingother "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/nowhere"
[ $rc -ne 0 ] && [[ $out == *"libdev.so not found at $T/nowhere/linux/x86_64-release"* ]] &&
    ok "an explicit drop without libdev.so stops the configure" || bad "missing override" "rc=$rc $out"

printf '#!/bin/sh\nAPPROVED_SDK_SONAME=libdev.so.1.0.3\n' > "$T/nopin.sh"
conf nopin "$T/january" "$T/nopin.sh"
[ $rc -ne 0 ] && [[ $out == *"Cannot read the approved SDK checksum"* ]] &&
    ok "a pin file without the checksum stops the configure" || bad "no pin" "rc=$rc $out"

# The real pin file parses (a parse failure would be reported before the drop check).
conf realpin "$T/no-such-drop" "$REAL_PIN"
[ $rc -ne 0 ] && [[ $out == *"was not found."* ]] && [[ $out != *"Cannot read the approved SDK checksum"* ]] &&
    ok "the checksum in build-appimage.sh is read" || bad "real pin" "rc=$rc $out"

# The launcher exports the configured drop, not a fixed one: run a copy of it
# with a stand-in cmake (no-op) and a stand-in app that prints LD_LIBRARY_PATH.
L="$T/repo"; mkdir -p "$L/qt/build" "$T/bin"
cp -- "$LAUNCHER" "$L/obsbot4linux"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/cmake"
printf '#!/bin/sh\necho "LD_LIBRARY_PATH=$LD_LIBRARY_PATH"\n' > "$L/qt/build/obsbot4linux"
chmod 755 "$T/bin/cmake" "$L/qt/build/obsbot4linux" "$L/obsbot4linux"
printf 'SDK_ROOT:PATH=%s\n' "$T/january" > "$L/qt/build/CMakeCache.txt"
lout=$(PATH="$T/bin:$PATH" LD_LIBRARY_PATH= "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -eq 0 ] && [[ $lout == "LD_LIBRARY_PATH=$T/january/linux/x86_64-release:" ]] &&
    ok "the launcher puts the configured drop on LD_LIBRARY_PATH" || bad "launcher" "rc=$lrc $lout"
printf 'OTHER:STRING=x\n' > "$L/qt/build/CMakeCache.txt"
lout=$(PATH="$T/bin:$PATH" "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -ne 0 ] && [[ $lout == *"no SDK_ROOT in"* ]] && ok "...and stops if the build has none" || bad "launcher no root" "rc=$lrc $lout"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
