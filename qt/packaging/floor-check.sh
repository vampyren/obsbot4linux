#!/usr/bin/env bash
# floor-check.sh — run the finished AppImage on the oldest supported system
# (issue #15). Release builds must pass it; build-appimage.sh runs it.
#
# Usage: floor-check.sh [--no-launch] FLOOR_ROOTFS GLIBC_VERSION APPIMAGE|APPDIR
#
# FLOOR_ROOTFS is an unpacked Ubuntu 24.04 system (how to make one:
# floor/README.md). Everything runs inside it with bubblewrap: read-only, no
# network, no root, no host libraries. The checks:
#   1. The floor is what it claims: Ubuntu 24.04 with glibc GLIBC_VERSION.
#   2. Ubuntu's own loader, with eager binding (every symbol resolved up front),
#      loads the executable. Then each plugin is opened in the started app
#      (its libraries loaded and initialised) with dlopen(RTLD_NOW |
#      RTLD_LOCAL): local like Qt, eager where Qt is usually lazy. A small
#      probe (floor/late-load.c, compiled here: needs a C compiler) does this
#      in place of the app's main(), one plugin per run. Any
#      missing library, symbol or symbol version fails, naming the file. Every
#      bundled library must be loaded this way; one that nothing loads is
#      opened on its own and listed.
#   3. Unless --no-launch: the real launcher (AppRun, with its pre-check) opens
#      the main window on a virtual display (Xvfb), and the app is still running
#      4 seconds later; its memory map must show the executable, and every
#      bundled ELF it mapped must be one step 2 checked (data files such as
#      fonts are not code and are skipped); Qt must report no bundled plugin it
#      failed to load; and --self-test must end with "no camera" (exit 3), the
#      only possible result in the sandbox.
# Exit: 0 all passed, 1 a check failed, 2 usage or environment error. (An app
# whose memory map cannot be read during the launch also exits 1: the check
# cannot tell that from a crash, and either way it does not pass.)
set -euo pipefail
unset CDPATH                            # cd must not print or search: paths below are captured

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=floor-lib.sh
. "$HERE/floor-lib.sh"
# shellcheck source=appdir-lib.sh
. "$HERE/appdir-lib.sh"

LAUNCH=1
if [ "${1:-}" = --no-launch ]; then LAUNCH=0; shift; fi
if [ $# -ne 3 ]; then
    echo "usage: floor-check.sh [--no-launch] FLOOR_ROOTFS GLIBC_VERSION APPIMAGE|APPDIR" >&2; exit 2
fi
FLOOR=$1 GLIBC_WANT=$2 TARGET=$3
LAUNCH_SECONDS=${FLOOR_LAUNCH_SECONDS:-60}   # how long the window may take (tests shorten it)
SELFTEST_SECONDS=${FLOOR_SELFTEST_SECONDS:-60}  # how long --self-test may take (tests shorten it)
# Whole seconds, no leading zero (shell arithmetic would read it as octal),
# at most 6 digits (a conservative cap, about 11 days).
case $LAUNCH_SECONDS in ''|*[!0-9]*|0*|???????*) echo "error: FLOOR_LAUNCH_SECONDS must be a whole number of seconds (1-999999)" >&2; exit 2 ;; esac
case $SELFTEST_SECONDS in ''|*[!0-9]*|0*|???????*) echo "error: FLOOR_SELFTEST_SECONDS must be a whole number of seconds (1-999999)" >&2; exit 2 ;; esac
FLOOR_ID=ubuntu FLOOR_VERSION=24.04
EXE_REL=usr/bin/obsbot4linux

die()  { echo "error: $*" >&2; exit 2; }
fail() { echo "floor check FAILED: $*" >&2; exit 1; }

command -v bwrap >/dev/null || die "bubblewrap (bwrap) is needed to run the floor check"
[ -d "$FLOOR" ] || die "floor system not found at $FLOOR (see qt/packaging/floor/README.md)"
FLOOR=$(cd -- "$FLOOR" && pwd)
[ -e "$TARGET" ] || die "$TARGET not found"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/floor-check.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT

# --- the AppDir to check: the AppImage's own payload, unpacked ---------------
if [ -d "$TARGET" ]; then
    APPDIR=$(cd -- "$TARGET" && pwd)
else
    TARGET_ABS=$(readlink -f -- "$TARGET")
    ( cd "$WORK" && env -u APPIMAGE_EXTRACT_AND_RUN "$TARGET_ABS" --appimage-extract >/dev/null ) ||
        die "could not unpack $TARGET (--appimage-extract failed)"
    APPDIR="$WORK/squashfs-root"
    [ -d "$APPDIR" ] || die "unpacking $TARGET produced no squashfs-root"
fi
# Physical path: loaded files are matched by their resolved paths.
APPDIR=$(realpath -e -- "$APPDIR") || die "cannot resolve $APPDIR"
[ -f "$APPDIR/$EXE_REL" ] || die "$EXE_REL not found in $TARGET"

# sandbox [ENV=VALUE...] -- COMMAND...: run COMMAND inside the floor, starting
# in a new empty directory (so a library named by a relative path never
# resolves, wherever the check was started from), with the
# floor's own timeout (SANDBOX_LIMIT seconds, default 120; status 124 or 137
# when reached). The ENV settings reach COMMAND only, through env: on timeout
# itself, LD_PRELOAD or LD_TRACE_LOADED_OBJECTS would act on timeout instead.
SANDBOX_LIMIT=120
sandbox() {
    local envs=() a
    while [ "$1" != -- ]; do envs+=("$1"); shift; done
    shift
    bwrap --unshare-all --die-with-parent --new-session --clearenv \
        --ro-bind "$FLOOR" / --dev /dev --proc /proc --tmpfs /tmp \
        --ro-bind "$APPDIR" /mnt --bind "$WORK/out" /srv --dir /tmp/cwd --chdir /tmp/cwd \
        --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin --setenv LANG C.UTF-8 \
        "${SANDBOX_EXTRA[@]}" timeout -k 10 "$SANDBOX_LIMIT" env "${envs[@]}" "$@"
}
mkdir -p "$WORK/out"
SANDBOX_EXTRA=()

# --- 1. the floor is the oldest supported system ------------------------------
osr="$FLOOR/etc/os-release"
[ -f "$osr" ] || [ -L "$osr" ] || die "$FLOOR has no etc/os-release: not a system root"
id=$(sandbox -- sh -c '. /etc/os-release && echo "$ID $VERSION_ID"') || die "cannot run commands inside $FLOOR"
[ "$id" = "$FLOOR_ID $FLOOR_VERSION" ] || die "$FLOOR is '$id', expected '$FLOOR_ID $FLOOR_VERSION'"
libc=$(sandbox -- getconf GNU_LIBC_VERSION) || die "cannot read the floor's glibc version"
[ "$libc" = "glibc $GLIBC_WANT" ] || die "the floor has $libc, but the AppImage targets glibc $GLIBC_WANT"
versions=$(sandbox -- dpkg-query -W -f '${Package} ${Version}\n' libglib2.0-0t64 libpulse0 libstdc++6) ||
    die "cannot read the floor's package versions (GLib, PulseAudio client, C++ runtime)"
echo ">> floor: Ubuntu $FLOOR_VERSION, $libc; $(echo "$versions" | paste -sd, - | sed 's/,/, /g')"

# --- 2. eager loader check: executable, then each plugin in the app's context --
LIST="$WORK/elves"
elf_files "$APPDIR" "$LIST" || die "cannot list the files of $TARGET"
declare -A role=()
plugins=() problems=0
while IFS= read -r -d '' f; do
    rel=${f#"$APPDIR"/}; rel=${rel#/}
    r=$(floor_role "$rel")
    case $r in
        unsafe)  echo "  $rel: path has whitespace, ':' or control characters — not used in Qt deployments, and the check does not handle such paths; rename it" >&2; problems=1 ;;
        unknown) echo "  $rel: ELF outside usr/bin, usr/lib, usr/plugins, usr/qml — no known loading context to check it in" >&2; problems=1 ;;
        *) role[$rel]=$r; [ "$r" = plugin ] && plugins+=("$rel") ;;
    esac
done < "$LIST"
[ "${role[$EXE_REL]:-}" = exe ] || die "$EXE_REL is not an ELF executable"
# Library lookups that depend on the working directory work only when the app
# is started from one place: a needed library named by a relative path
# ("lib/x/libm.so.6", "../../lib/libm.so.6"), or a search path (RPATH/RUNPATH)
# entry that is relative or empty (empty means the current directory). Refused
# for every bundled file before any run, whatever a run's own directory would
# resolve. A needed library named by an absolute path is refused too: it is
# the build machine's path, and so is an absolute search path entry, with one
# exception: the January SDK's libdev.so.1.0.3 carries exactly this one from
# OBSBOT's build machine (the build pins OBSBOT's original file by checksum;
# linuxdeploy then strips it and replaces the empty last entry of its RUNPATH
# with $ORIGIN). Any other file or entry is refused. Adopting another SDK means
# changing this line and the file name below, with APPROVED_SDK_* in
# build-appimage.sh and SDK_RP and the file name in tests/test-floor-check.sh
# (and the docs listed there).
SDK_BUILD_RUNPATH=/home/qy/workspace/obsbot_device_2026_1_19/obsbot_device/build/rundir/RelWithDebInfo/lib
# ($ORIGIN, the file's own directory, is fine.)
for rel in "${!role[@]}"; do
    dyn=$(LC_ALL=C readelf -dW "$APPDIR/$rel" 2>&1) || die "cannot read the dynamic section of $rel"
    while IFS= read -r n; do
        case $n in
            '$ORIGIN'/*|'${ORIGIN}'/*) ;;
            /*) echo "  $rel: needs a library by the absolute path $n (a build-machine path)" >&2; problems=1 ;;
            */*) echo "  $rel: needs a library by a relative path, which depends on the working directory: $n" >&2; problems=1 ;;
        esac
    done < <(sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' <<< "$dyn")
    while IFS= read -r sp; do
        while IFS= read -r e; do
            case $e in
                '$ORIGIN'|'$ORIGIN'/*|'${ORIGIN}'|'${ORIGIN}'/*) ;;
                /*) case "$rel|$e" in
                        "usr/lib/libdev.so.1.0.3|$SDK_BUILD_RUNPATH") ;;   # the January SDK as shipped (see above)
                        *) echo "  $rel: library search path has the absolute entry '$e' (a build-machine path; use \$ORIGIN)" >&2; problems=1 ;;
                    esac ;;
                '') echo "  $rel: library search path ($sp) has an empty entry, which means the working directory" >&2; problems=1 ;;
                *) echo "  $rel: library search path has the relative entry '$e', which depends on the working directory" >&2; problems=1 ;;
            esac
        done < <(floor_path_entries "$sp")
    done < <(sed -n 's/.*(R\(UN\)\{0,1\}PATH).*\[\(.*\)\].*/\2/p' <<< "$dyn")
done
[ $problems -eq 0 ] || fail "bundled files the loader check refuses (above)"

declare -A covered=()       # AppDir-relative path -> 1, for every bundled file a run loaded
# cover NAME PATHS_FILE: record the bundled files in PATHS_FILE as covered;
# a loaded file outside the AppImage and the system library dirs is a problem.
cover() {
    local p rel bad=0
    while IFS= read -r p; do
        if [ "${p#/mnt/}" != "$p" ]; then
            rel=$(realpath -e -- "$APPDIR/${p#/mnt/}" 2>/dev/null) || { echo "  $1: loaded $p, which does not resolve" >&2; bad=1; continue; }
            covered[${rel#"$APPDIR"/}]=1
        elif [ "$p" != /srv/floor-late-load.so ] && ! floor_system_path "$p"; then
            echo "  $1: loaded $p, outside both the AppImage and the system library directories" >&2; bad=1
        fi
    done < "$2"
    return $bad
}

# The executable's startup set: a full eager trace, every problem listed.
st=0
sandbox LD_TRACE_LOADED_OBJECTS=1 LD_WARN=yes LD_BIND_NOW=1 -- \
    /lib64/ld-linux-x86-64.so.2 "/mnt/$EXE_REL" > "$WORK/o" 2> "$WORK/e" || st=$?
if ! parse_loader_trace "$WORK/o" "$WORK/e" "$st" "$WORK/p" 2> "$WORK/why"; then
    echo "  $EXE_REL:" >&2; cat "$WORK/why" >&2
    fail "the executable does not load on Ubuntu $FLOOR_VERSION (above); plugins not checked"
fi
cover "$EXE_REL" "$WORK/p" || fail "the executable loads files from unexpected places (above)"

# Each plugin opened in the started app (its libraries loaded, bound eagerly
# and their constructors run), with dlopen(RTLD_NOW | RTLD_LOCAL): local like
# Qt, and stricter, as Qt binds lazily. Done by the late-load probe
# (floor/late-load.c) in place of the app's main(), one plugin per run. The app
# sees /sys read-only here too, as on a desktop (the OBSBOT SDK needs it).
SANDBOX_EXTRA=(--ro-bind /sys /sys)
"${CC:-cc}" -shared -fPIC -O2 -o "$WORK/out/floor-late-load.so" "$HERE/floor/late-load.c" 2> "$WORK/cc.log" ||
    { cat "$WORK/cc.log" >&2; die "cannot compile the late-load probe (needs a C compiler: \$CC or cc)"; }
st=0
sandbox LD_TRACE_LOADED_OBJECTS=1 LD_WARN=yes LD_BIND_NOW=1 LD_PRELOAD=/srv/floor-late-load.so -- \
    /lib64/ld-linux-x86-64.so.2 /bin/true > "$WORK/o" 2> "$WORK/e" || st=$?
parse_loader_trace "$WORK/o" "$WORK/e" "$st" "$WORK/p" 2> "$WORK/why" ||
    { cat "$WORK/why" >&2; die "the late-load probe, built here, does not load on Ubuntu $FLOOR_VERSION"; }
# probe TARGET: start the app with the probe opening TARGET; result in $WORK/p.
probe() {
    local st=0
    rm -f "$WORK/out/probe.out"
    sandbox LD_PRELOAD=/srv/floor-late-load.so LD_BIND_NOW=1 FLOOR_PLUGIN="$1" FLOOR_OUT=/srv/probe.out FLOOR_EXE="/mnt/$EXE_REL" HOME=/tmp -- \
        "/mnt/$EXE_REL" > "$WORK/e" 2>&1 || st=$?
    [ -f "$WORK/out/probe.out" ] || : > "$WORK/out/probe.out"
    parse_late_load "$WORK/out/probe.out" "$st" "$WORK/p" 2> "$WORK/why"
}
# probe_failed NAME: report the last probe run's problems.
probe_failed() {
    echo "  $1:" >&2; cat "$WORK/why" >&2
    [ -s "$WORK/e" ] && { echo "    the app's output:" >&2; tail -n 5 "$WORK/e" | sed 's/^/      /' >&2; }
    return 0
}
# First, the app must start in the probe at all (opening libc, already loaded):
# otherwise every plugin would fail with the same error.
probe libc.so.6 || { probe_failed "$EXE_REL (started without a plugin)"; fail "the app does not start in the plugin probe on Ubuntu $FLOOR_VERSION (above); plugins not checked"; }
# late NAME REL: open the bundled file REL in the started app; record what loaded.
late() {
    local p found=0
    probe "/mnt/$2" || { probe_failed "$1"; return 1; }
    while IFS= read -r p; do                # matched by file identity, as the loader does
        [ "${p#/mnt/}" != "$p" ] && [ "$APPDIR/${p#/mnt/}" -ef "$APPDIR/$2" ] && found=1
    done < "$WORK/p"
    [ $found -eq 1 ] || { echo "  $1: the probe did not report the file itself as loaded" >&2; return 1; }
    cover "$1" "$WORK/p"
}
failed=0
for p in "${plugins[@]}"; do late "$p" "$p" || failed=$((failed + 1)); done
[ $failed -eq 0 ] || fail "$failed of ${#plugins[@]} plugins do not load in the running app (above)"
uncovered=()
for rel in "${!role[@]}"; do
    [ "${role[$rel]}" = library ] && [ -z "${covered[$rel]:-}" ] && uncovered+=("$rel")
done
# A bundled library nothing bundled loads (a leftover dependency of a library
# the user's system provides) is never used by the app as shipped, but it is
# still checked: opened on its own in the running app, like a plugin.
if [ ${#uncovered[@]} -gt 0 ]; then
    mapfile -t uncovered < <(printf '%s\n' "${uncovered[@]}" | sort)
    for rel in "${uncovered[@]}"; do late "$rel (loaded by nothing bundled)" "$rel" || failed=$((failed + 1)); done
    [ $failed -eq 0 ] || fail "$failed bundled libraries that nothing loads do not load on their own (above)"
fi
nlib=0; for rel in "${!role[@]}"; do [ "${role[$rel]}" = library ] && nlib=$((nlib + 1)); done
echo ">> loader check OK: the executable starts with eager binding; all ${#plugins[@]} plugins open in the started app;" \
     "$nlib bundled libraries covered (${#uncovered[@]} that nothing bundled loads, opened on their own${uncovered:+: ${uncovered[*]##*/}})"

[ $LAUNCH -eq 1 ] || { echo ">> floor check OK (launch test skipped: --no-launch)"; exit 0; }

# --- 3. the real launch ----------------------------------------------------------
cat > "$WORK/launch.sh" <<'EOF'
#!/bin/sh
# Inside the floor. Writes window, maps, app.log, selftest.log, selftest.rc to /srv.
LIMIT=$1 SELFTEST_LIMIT=$2
mkdir -p /tmp/home /tmp/run && chmod 700 /tmp/run
export HOME=/tmp/home XDG_RUNTIME_DIR=/tmp/run DISPLAY=:99
Xvfb :99 -screen 0 1600x1100x24 -nolisten tcp > /srv/xvfb.log 2>&1 &
XV=$!
ms() { date +%s%3N; }                   # wall clock in milliseconds
# Ready when it answers, not when its socket appears (that comes first): new
# attempts for 10 seconds, each bounded to 2 s (a display can accept a
# connection and never reply).
ready() { timeout -k 1 2 xwininfo -root > /dev/null 2>&1; }
end=$(( $(ms) + 10000 ))
until ready; do
    [ "$(ms)" -lt "$end" ] || { echo no > /srv/xvfb-not-ready; kill $XV 2>/dev/null; exit 0; }
    sleep 0.25
done
QT_DEBUG_PLUGINS=1 /mnt/AppRun > /srv/app.log 2>&1 &
APP=$!                                  # AppRun execs the app: same process
# Running, not exited and not a zombie waiting to be reaped.
alive() { s=$(sed 's/.*) //' /proc/$APP/stat 2>/dev/null | cut -d' ' -f1) && [ -n "$s" ] && [ "$s" != Z ] && [ "$s" != X ]; }
# find_window: set win to the app's main window, if one is shown.
find_window() {
    for id in $(timeout -k 1 2 xwininfo -root -tree 2>/dev/null | awk '/"OBSBOT/ { print $1 }'); do
        info=$(timeout -k 1 2 xwininfo -id "$id" 2>/dev/null)
        w=$(printf '%s\n' "$info" | awk '/Width:/ { print $2 }')
        if printf '%s\n' "$info" | grep -q IsViewable && [ "${w:-0}" -gt 200 ]; then win=$id; return; fi
    done
}
# Look every half second until LIMIT seconds have passed, and once more at
# the end (a window that appeared during the last pause still counts).
win=''; gone=0; wend=$(( $(ms) + LIMIT * 1000 ))
while :; do
    alive || { gone=1; break; }
    find_window
    [ -z "$win" ] || break
    [ "$(ms)" -lt "$wend" ] || break
    sleep 0.5
done
# No window: the app either exited (during the wait, or in its last half
# second) or is still running without one.
[ -n "$win" ] || [ $gone -eq 1 ] || alive || gone=1
[ $gone -eq 0 ] || echo exited > /srv/exited
if [ -n "$win" ]; then
    echo "$win" > /srv/window
    sleep 4                             # let QML finish loading
    # One passing outcome: running before and after its memory map was read.
    # Anything else (exited, zombie, unreadable map) leaves no maps file.
    # The path is everything after the first five fields (it may contain spaces).
    if alive && sed -E 's/^([^ ]+ +){5}//' /proc/$APP/maps > /srv/maps.all 2>/dev/null && alive; then
        grep '^/' /srv/maps.all | sort -u > /srv/maps
    fi
fi
kill $APP 2>/dev/null
i=0; while alive && [ $i -lt 20 ]; do sleep 0.5; i=$((i+1)); done
alive && kill -KILL $APP 2>/dev/null       # ignored TERM: not this check's concern
wait $APP 2>/dev/null
timeout -k 5 "$SELFTEST_LIMIT" env QT_QPA_PLATFORM=offscreen /mnt/AppRun --self-test > /srv/selftest.log 2>&1
echo $? > /srv/selftest.rc
kill $XV 2>/dev/null; wait $XV 2>/dev/null
exit 0
EOF
# The app also sees the kernel's device list (/sys, read-only, set above), as
# on a real desktop: the OBSBOT SDK crashes without it. /dev stays minimal, so
# no camera is ever opened.
# A hard limit on the whole launch: nothing in it may stall a release build.
TOTAL=$((LAUNCH_SECONDS + SELFTEST_SECONDS + 60)); st=0
SANDBOX_LIMIT=$TOTAL
sandbox -- sh -s "$LAUNCH_SECONDS" "$SELFTEST_SECONDS" < "$WORK/launch.sh" || st=$?
case $st in
    0) ;;
    124|137)
        for f in app.log selftest.log xvfb.log; do
            [ -s "$WORK/out/$f" ] && { echo "  $f:" >&2; tail -n 10 "$WORK/out/$f" | sed 's/^/    /' >&2; }
        done
        fail "the launch test did not finish within ${TOTAL}s" ;;
    *) die "the launch sandbox could not run (status $st)" ;;
esac
O="$WORK/out"
if [ -e "$O/xvfb-not-ready" ]; then
    echo "  the virtual display (Xvfb) did not answer; its output:" >&2
    tail -n 10 "$O/xvfb.log" 2>/dev/null | sed 's/^/    /' >&2
    die "the launch test could not start its virtual display"
fi
if [ ! -s "$O/window" ]; then
    if [ -e "$O/exited" ]; then echo "  the app exited before showing its window; its output:" >&2
    else echo "  the main window did not appear within ${LAUNCH_SECONDS}s; the app's output:" >&2; fi
    tail -n 15 "$O/app.log" 2>/dev/null | sed 's/^/    /' >&2
    fail "the app did not open its window on Ubuntu $FLOOR_VERSION"
fi
if [ ! -e "$O/maps" ]; then
    echo "  the app was not running 4 seconds after its window appeared (or its memory map could not be read); its output:" >&2
    tail -n 15 "$O/app.log" 2>/dev/null | sed 's/^/    /' >&2
    fail "the app did not keep running on Ubuntu $FLOOR_VERSION"
fi
grep -qx "/mnt/$EXE_REL" "$O/maps" 2>/dev/null ||
    fail "the running app's memory map does not show /mnt/$EXE_REL: cannot tell what it loaded"
bad=0
nloaded=0 nplug=0
while IFS= read -r p; do
    case $p in /mnt/*) ;; *) continue ;; esac
    rel=$(realpath -e -- "$APPDIR/${p#/mnt/}" 2>/dev/null) || fail "the app mapped $p, which does not resolve inside the AppImage"
    # Data files Qt maps (fonts, translations) are not code: skipped, but only
    # once their first bytes were actually read and are not the ELF magic.
    # (Step 2 already refused unreadable files; this guards a later change.)
    magic=$(od -An -tx1 -N4 -- "$rel" 2>/dev/null) || fail "the app mapped ${rel#"$APPDIR"/}, which the check cannot read"
    rel=${rel#"$APPDIR"/}
    [ "${magic//[[:space:]]/}" = 7f454c46 ] || continue
    nloaded=$((nloaded + 1))
    [ "${role[$rel]:-}" = plugin ] && nplug=$((nplug + 1))
    if [ -z "${role[$rel]:-}" ]; then
        echo "  the app mapped $rel, which is not a bundled ELF the check knows" >&2; bad=1
    elif [ "${role[$rel]}" = library ] && [ -z "${covered[$rel]:-}" ]; then
        echo "  the app loaded $rel, which no loader run covered" >&2; bad=1
    fi
done < "$O/maps"
# Only bundled files count: Qt also probes optional system libraries
# (PipeWire, VA-API) that a minimal system may lack, and carries on without them.
if grep -E '(Cannot load library|loadPlugin failed).*/mnt/' "$O/app.log" > "$WORK/plugfail"; then
    echo "  Qt failed to load bundled files:" >&2; sed 's/^/    /' "$WORK/plugfail" >&2; bad=1
fi
rc=$(cat "$O/selftest.rc" 2>/dev/null || echo none)
if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
    echo "  --self-test did not finish within ${SELFTEST_SECONDS}s; its output:" >&2
    tail -n 10 "$O/selftest.log" 2>/dev/null | sed 's/^/    /' >&2; bad=1
elif [ "$rc" != 3 ]; then
    echo "  --self-test exited $rc, expected 3 (no camera in the sandbox); its output:" >&2
    tail -n 10 "$O/selftest.log" 2>/dev/null | sed 's/^/    /' >&2; bad=1
fi
[ $bad -eq 0 ] || fail "the launch on Ubuntu $FLOOR_VERSION showed problems (above)"
echo ">> launch OK: main window shown; the app mapped $nloaded bundled files ($nplug plugins), all checked above; --self-test: no camera (3)"
echo ">> floor check OK"
