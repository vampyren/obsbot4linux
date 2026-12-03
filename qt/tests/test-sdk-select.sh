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

# Stand-in drops: libdev.so (linked) and libdev.so.1.0.3 (loaded at run time).
# "january" holds the pinned bytes in both, "may" other bytes in both; "mixed"
# has the pinned libdev.so but another libdev.so.1.0.3.
drop() {
    mkdir -p "$T/$1/linux/x86_64-release" "$T/$1/include"
    printf '%s' "$2" > "$T/$1/linux/x86_64-release/libdev.so"
    printf '%s' "${3:-$2}" > "$T/$1/linux/x86_64-release/libdev.so.1.0.3"
}
drop january "january-bytes"
drop may "may-bytes"
drop jan-copy "january-bytes"
drop mixed "january-bytes" "other-bytes"
drop norun "january-bytes"; rm "$T/norun/linux/x86_64-release/libdev.so.1.0.3"
PIN_SHA=$(printf '%s' january-bytes | sha256sum | cut -d' ' -f1)
printf '#!/bin/sh\nAPPROVED_SDK_SONAME=libdev.so.1.0.3\nAPPROVED_SDK_SHA256=%s\n' "$PIN_SHA" > "$T/pin.sh"
mkdir -p "$T/proj"
cat > "$T/proj/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.21)
project(sdk_select_test NONE)
include("$MODULE")
file(WRITE "\${CMAKE_BINARY_DIR}/sdk_lib.txt" "\${SDK_LIB}")
# Stands in for the app: built only after the SDK guard passes.
add_custom_target(app ALL COMMAND "\${CMAKE_COMMAND}" -E touch "\${CMAKE_BINARY_DIR}/app.built")
obsbot_sdk_guard(app)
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
[ $rc -ne 0 ] && [[ $out == *"does not hold the January 2026 build"* ]] && [[ $out == *"with sha256 $PIN_SHA"* ]] &&
    ok "other bytes in the default location stop the configure" || bad "wrong bytes at default" "rc=$rc $out"

conf mixeddef "$T/mixed" "$T/pin.sh"
[ $rc -ne 0 ] && [[ $out == *"does not hold the January 2026 build"* ]] &&
    ok "a pinned libdev.so with another run-time file (libdev.so.1.0.3) is not the January build" || bad "mixed at default" "rc=$rc $out"
conf mixedexp "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/mixed"
[ $rc -eq 0 ] && [[ $out == *"is not the January 2026 build the releases ship"* ]] &&
    [[ $out == *"libdev.so.1.0.3 sha256 $(printf other-bytes | sha256sum | cut -d' ' -f1)"* ]] &&
    ok "...and chosen explicitly, it gets the warning naming both checksums" || bad "mixed explicit" "rc=$rc $out"
conf norun "$T/norun" "$T/pin.sh"
[ $rc -ne 0 ] && [[ $out == *"does not hold the January 2026 build"* ]] && [[ $out == *"libdev.so.1.0.3 sha256 (missing)"* ]] &&
    ok "a default drop without its run-time file stops the configure, saying it is missing" || bad "no run-time file" "rc=$rc $out"

# A relative SDK_ROOT becomes one absolute path, read against the source
# folder whatever its type and wherever cmake is started, in CMake and in the
# cache the launcher reads.
mkdir -p "$T/elsewhere/deeper"
for ty in "" ":PATH" ":STRING"; do
    n="rel${ty#:}"
    (cd "$T/elsewhere/deeper" && conf "$n" "$T/january" "$T/pin.sh" "-DSDK_ROOT$ty=../jan-copy"; exit $rc); rc=$?
    [ $rc -eq 0 ] && [ "$(cat "$T/b-$n/sdk_lib.txt" 2>/dev/null)" = "$T/jan-copy/linux/x86_64-release" ] &&
        grep -qx "SDK_ROOT:PATH=$T/jan-copy" "$T/b-$n/CMakeCache.txt" &&
        ok "a relative SDK_ROOT${ty:- (untyped)} is read against the source folder and stored absolute" ||
        bad "relative root${ty:- untyped}" "rc=$rc $(grep '^SDK_ROOT' "$T/b-$n/CMakeCache.txt" 2>/dev/null)"
done

# Every build re-checks the SDK bytes, not file dates: the May bytes copied over
# a configured January drop with the old dates kept stop the next build before
# the app is built. An explicitly chosen May drop still builds.
drop jan-keep "january-bytes"
conf keep "$T/jan-keep" "$T/pin.sh"
"$CMAKE" --build "$T/b-keep" >/dev/null 2>&1; brc1=$?
K="$T/jan-keep/linux/x86_64-release"; touch -r "$K/libdev.so" "$T/stamp"
printf 'may-bytes' > "$K/libdev.so"; printf 'may-bytes' > "$K/libdev.so.1.0.3"
touch -r "$T/stamp" "$K/libdev.so" "$K/libdev.so.1.0.3"
rm -f "$T/b-keep/app.built"
bout=$("$CMAKE" --build "$T/b-keep" 2>&1 | tr -s ' \n' '  '); brc=${PIPESTATUS[0]}
[ $rc -eq 0 ] && [ $brc1 -eq 0 ] && [ $brc -ne 0 ] && [ ! -e "$T/b-keep/app.built" ] &&
    [[ $bout == *"changed since this build folder was configured"* ]] && [[ $bout == *"Delete the build folder"* ]] &&
    ok "SDK bytes swapped with their dates kept stop the next build before the app" || bad "date-preserving swap" "brc1=$brc1 brc=$brc $bout"
# ...and a later configure of the same folder (by hand, or the automatic one a
# newer library date starts) does not accept the swapped bytes as its new
# reference: an explicitly chosen drop swapped in place stops it.
drop exp-keep "january-bytes"
conf expkeep "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/exp-keep"
"$CMAKE" --build "$T/b-expkeep" >/dev/null 2>&1; brc1=$?
E="$T/exp-keep/linux/x86_64-release"
printf 'may-bytes' > "$E/libdev.so"; printf 'may-bytes' > "$E/libdev.so.1.0.3"
conf expkeep "$T/january" "$T/pin.sh"
[ $brc1 -eq 0 ] && [ $rc -ne 0 ] && [[ $out == *"changed since this build folder was configured"* ]] &&
    [[ $out == *"Delete the build folder"* ]] &&
    ok "a reconfigure after the SDK changed in place stops and asks for a clean build" || bad "reconfigure after swap" "brc1=$brc1 rc=$rc $out"
# Choosing another drop for the same folder is fine (everything recompiles).
conf expkeep "$T/january" "$T/pin.sh" -DSDK_ROOT="$T/jan-copy"
[ $rc -eq 0 ] && [ "$(cat "$T/b-expkeep/sdk_lib.txt")" = "$T/jan-copy/linux/x86_64-release" ] &&
    ok "...while choosing another drop for the folder is accepted" || bad "switch root" "rc=$rc $out"
rm -f "$T/b-may/app.built"
bout=$("$CMAKE" --build "$T/b-may" 2>&1 | tr -s ' \n' '  '); brc=${PIPESTATUS[0]}
[ $brc -eq 0 ] && [ -e "$T/b-may/app.built" ] &&
    ok "...while an explicitly chosen May drop builds" || bad "explicit may builds" "brc=$brc $bout"

# A later build re-runs the check when the pin changes (CMAKE_CONFIGURE_DEPENDS).
cp "$T/pin.sh" "$T/pin2.sh"
conf rerun "$T/january" "$T/pin2.sh"
printf '#!/bin/sh\nAPPROVED_SDK_SONAME=libdev.so.1.0.3\nAPPROVED_SDK_SHA256=%s\n' "$(printf x | sha256sum | cut -d' ' -f1)" > "$T/pin2.sh"
touch -d '+5 seconds' "$T/pin2.sh"     # newer than the configure, whatever the clock's granularity
bout=$("$CMAKE" --build "$T/b-rerun" 2>&1 | tr -s ' \n' '  '); brc=${PIPESTATUS[0]}
[ $rc -eq 0 ] && [ $brc -ne 0 ] && [[ $bout == *"does not hold the January 2026 build"* ]] &&
    ok "a changed pin makes the next build re-run the check" || bad "rerun on pin change" "rc=$rc brc=$brc $bout"
drop jan-swap "january-bytes"
conf swap "$T/jan-swap" "$T/pin.sh"
printf 'may-bytes' > "$T/jan-swap/linux/x86_64-release/libdev.so.1.0.3"
touch -d '+5 seconds' "$T/jan-swap/linux/x86_64-release/libdev.so.1.0.3"
bout=$("$CMAKE" --build "$T/b-swap" 2>&1 | tr -s ' \n' '  '); brc=${PIPESTATUS[0]}
[ $rc -eq 0 ] && [ $brc -ne 0 ] && [[ $bout == *"does not hold the January 2026 build"* ]] &&
    ok "...and so does a changed SDK file" || bad "rerun on SDK change" "rc=$rc brc=$brc $bout"

conf emptyroot "$T/january" "$T/pin.sh" -DSDK_ROOT=
[ $rc -eq 0 ] && [ "$(cat "$T/b-emptyroot/sdk_lib.txt")" = "$T/january/linux/x86_64-release" ] &&
    ok "an empty -DSDK_ROOT= means the default" || bad "empty root" "rc=$rc $out"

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
# The stand-in cmake records a configure (-S) and otherwise does nothing.
printf '#!/bin/sh\n[ "$1" = -S ] && echo configured >> %q\nexit 0\n' "$T/configured" > "$T/bin/cmake"
touch "$L/qt/build/Makefile"
printf '#!/bin/sh\necho "LD_LIBRARY_PATH=$LD_LIBRARY_PATH"\n' > "$L/qt/build/obsbot4linux"
chmod 755 "$T/bin/cmake" "$L/qt/build/obsbot4linux" "$L/obsbot4linux"
printf 'SDK_ROOT:PATH=%s\n' "$T/january" > "$L/qt/build/CMakeCache.txt"
lout=$(PATH="$T/bin:$PATH" LD_LIBRARY_PATH= "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -eq 0 ] && [[ $lout == "LD_LIBRARY_PATH=$T/january/linux/x86_64-release" ]] && [ ! -e "$T/configured" ] &&
    ok "the launcher puts the configured drop on LD_LIBRARY_PATH, with no empty entry" || bad "launcher" "rc=$lrc $lout"
lout=$(PATH="$T/bin:$PATH" LD_LIBRARY_PATH=/x "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -eq 0 ] && [[ $lout == "LD_LIBRARY_PATH=$T/january/linux/x86_64-release:/x" ]] &&
    ok "...ahead of an existing LD_LIBRARY_PATH" || bad "launcher existing path" "rc=$lrc $lout"
printf 'SDK_ROOT:STRING=%s\n' "$T/may" > "$L/qt/build/CMakeCache.txt"
lout=$(PATH="$T/bin:$PATH" LD_LIBRARY_PATH= "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -eq 0 ] && [[ $lout == "LD_LIBRARY_PATH=$T/may/linux/x86_64-release" ]] &&
    ok "...whatever type the cache gave SDK_ROOT" || bad "launcher typed cache" "rc=$lrc $lout"
rm -f "$L/qt/build/Makefile"
lout=$(PATH="$T/bin:$PATH" LD_LIBRARY_PATH= "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -eq 0 ] && [ -s "$T/configured" ] &&
    ok "the launcher configures again when an earlier configure left no build files" || bad "launcher reconfigure" "rc=$lrc $lout"
touch "$L/qt/build/Makefile"
printf 'OTHER:STRING=x\n' > "$L/qt/build/CMakeCache.txt"
lout=$(PATH="$T/bin:$PATH" "$L/obsbot4linux" 2>&1); lrc=$?
[ $lrc -ne 0 ] && [[ $lout == *"no SDK_ROOT in"* ]] && ok "...and stops if the build has none" || bad "launcher no root" "rc=$lrc $lout"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
