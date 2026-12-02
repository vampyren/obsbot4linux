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
#   2. Ubuntu's own loader, with eager binding (every symbol resolved up front,
#      as a strict loader would), loads the executable, and then each plugin in
#      the context the app gives it (the executable's libraries plus the plugin
#      and its own dependencies). Any missing library, symbol or symbol version
#      fails, naming the file. Every bundled library must be reached this way.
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
case $LAUNCH_SECONDS in ''|*[!0-9]*|0) echo "error: FLOOR_LAUNCH_SECONDS must be a whole number of seconds" >&2; exit 2 ;; esac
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

# sandbox [ENV=VALUE...] -- COMMAND...: run COMMAND inside the floor.
sandbox() {
    local envs=() a
    while [ "$1" != -- ]; do a=$1; envs+=(--setenv "${a%%=*}" "${a#*=}"); shift; done
    shift
    bwrap --unshare-all --die-with-parent --new-session --clearenv \
        --ro-bind "$FLOOR" / --dev /dev --proc /proc --tmpfs /tmp \
        --ro-bind "$APPDIR" /mnt --bind "$WORK/out" /srv \
        --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin --setenv LANG C.UTF-8 \
        "${SANDBOX_EXTRA[@]}" "${envs[@]}" "$@"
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
        unsafe)  echo "  $rel: path has whitespace, ':' or control characters — the loader cannot be given it; rename it" >&2; problems=1 ;;
        unknown) echo "  $rel: ELF outside usr/bin, usr/lib, usr/plugins, usr/qml — no known loading context to check it in" >&2; problems=1 ;;
        *) role[$rel]=$r; [ "$r" = plugin ] && plugins+=("$rel") ;;
    esac
done < "$LIST"
[ "${role[$EXE_REL]:-}" = exe ] || die "$EXE_REL is not an ELF executable"
[ $problems -eq 0 ] || fail "files the loader check cannot cover (above)"

declare -A covered=()       # AppDir-relative path -> 1, for every bundled file a trace loaded
# trace NAME [PLUGIN_REL]: one eager loader run; records what it loaded.
trace() {
    local name=$1 pre=() st=0 p rel ok=0 bad=0
    [ $# -eq 2 ] && pre=(LD_PRELOAD="/mnt/$2")
    sandbox LD_TRACE_LOADED_OBJECTS=1 LD_WARN=yes LD_BIND_NOW=1 "${pre[@]}" -- \
        /lib64/ld-linux-x86-64.so.2 "/mnt/$EXE_REL" > "$WORK/o" 2> "$WORK/e" || st=$?
    if ! parse_loader_trace "$WORK/o" "$WORK/e" "$st" "$WORK/p" 2> "$WORK/why"; then
        echo "  $name:" >&2; cat "$WORK/why" >&2; return 1
    fi
    while IFS= read -r p; do
        if [ "${p#/mnt/}" != "$p" ]; then
            rel=$(realpath -e -- "$APPDIR/${p#/mnt/}" 2>/dev/null) || { echo "  $name: loaded $p, which does not resolve" >&2; bad=1; continue; }
            rel=${rel#"$APPDIR"/}
            covered[$rel]=1
            [ $# -eq 2 ] && [ "$rel" = "$2" ] && ok=1
        elif ! floor_system_path "$p"; then
            echo "  $name: loaded $p, outside both the AppImage and the system library directories" >&2; bad=1
        fi
    done < "$WORK/p"
    if [ $# -eq 2 ] && [ $ok -eq 0 ]; then echo "  $name: the loader did not load the plugin itself" >&2; bad=1; fi
    return $bad
}
failed=0
# Every plugin run includes the executable's own libraries, so stop at once if
# those already fail rather than repeat the same errors per plugin.
trace "$EXE_REL" || fail "the executable does not load on Ubuntu $FLOOR_VERSION (above); plugins not checked"
for p in "${plugins[@]}"; do trace "$p" "$p" || failed=$((failed + 1)); done
[ $failed -eq 0 ] || fail "$failed of $(( ${#plugins[@]} + 1 )) loader runs reported problems (above)"
uncovered=()
for rel in "${!role[@]}"; do
    [ "${role[$rel]}" = library ] && [ -z "${covered[$rel]:-}" ] && uncovered+=("$rel")
done
# A bundled library nothing bundled loads (a leftover dependency of a library
# the user's system provides) is never used by the app as shipped, but it is
# still checked: on its own, in the executable's context, like a plugin.
if [ ${#uncovered[@]} -gt 0 ]; then
    mapfile -t uncovered < <(printf '%s\n' "${uncovered[@]}" | sort)
    for rel in "${uncovered[@]}"; do trace "$rel (loaded by nothing bundled)" "$rel" || failed=$((failed + 1)); done
    [ $failed -eq 0 ] || fail "$failed bundled libraries that nothing loads do not load on their own (above)"
fi
nlib=0; for rel in "${!role[@]}"; do [ "${role[$rel]}" = library ] && nlib=$((nlib + 1)); done
echo ">> loader check OK: executable + ${#plugins[@]} plugins with eager binding; $nlib bundled libraries covered" \
     "(${#uncovered[@]} that nothing bundled loads, checked on their own${uncovered:+: ${uncovered[*]##*/}})"

[ $LAUNCH -eq 1 ] || { echo ">> floor check OK (launch test skipped: --no-launch)"; exit 0; }

# --- 3. the real launch ----------------------------------------------------------
cat > "$WORK/launch.sh" <<'EOF'
#!/bin/sh
# Inside the floor. Writes window, maps, app.log, selftest.log, selftest.rc to /srv.
LIMIT=$1
mkdir -p /tmp/home /tmp/run && chmod 700 /tmp/run
export HOME=/tmp/home XDG_RUNTIME_DIR=/tmp/run DISPLAY=:99
Xvfb :99 -screen 0 1600x1100x24 -nolisten tcp > /srv/xvfb.log 2>&1 &
XV=$!
i=0; while [ ! -e /tmp/.X11-unix/X99 ] && [ $i -lt 40 ]; do sleep 0.25; i=$((i+1)); done
QT_DEBUG_PLUGINS=1 /mnt/AppRun > /srv/app.log 2>&1 &
APP=$!                                  # AppRun execs the app: same process
# Running, not exited and not a zombie waiting to be reaped.
alive() { s=$(sed 's/.*) //' /proc/$APP/stat 2>/dev/null | cut -d' ' -f1) && [ -n "$s" ] && [ "$s" != Z ] && [ "$s" != X ]; }
win=''; i=0; gone=0
while [ -z "$win" ] && [ $i -lt $((LIMIT * 2)) ]; do
    alive || { gone=1; break; }
    for id in $(xwininfo -root -tree 2>/dev/null | awk '/"OBSBOT/ { print $1 }'); do
        info=$(xwininfo -id "$id" 2>/dev/null)
        w=$(printf '%s\n' "$info" | awk '/Width:/ { print $2 }')
        if printf '%s\n' "$info" | grep -q IsViewable && [ "${w:-0}" -gt 200 ]; then win=$id; break; fi
    done
    [ -n "$win" ] || { sleep 0.5; i=$((i+1)); }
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
kill $APP 2>/dev/null; wait $APP 2>/dev/null
QT_QPA_PLATFORM=offscreen /mnt/AppRun --self-test > /srv/selftest.log 2>&1
echo $? > /srv/selftest.rc
kill $XV 2>/dev/null; wait $XV 2>/dev/null
exit 0
EOF
# The app also sees the kernel's device list (/sys, read-only), as on a real
# desktop: the OBSBOT SDK crashes without it. /dev stays minimal, so no camera
# is ever opened.
SANDBOX_EXTRA=(--ro-bind /sys /sys)
sandbox -- sh -s "$LAUNCH_SECONDS" < "$WORK/launch.sh" || die "the launch sandbox could not run"
O="$WORK/out"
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
if [ "$rc" != 3 ]; then
    echo "  --self-test exited $rc, expected 3 (no camera in the sandbox); its output:" >&2
    tail -n 10 "$O/selftest.log" 2>/dev/null | sed 's/^/    /' >&2; bad=1
fi
[ $bad -eq 0 ] || fail "the launch on Ubuntu $FLOOR_VERSION showed problems (above)"
echo ">> launch OK: main window shown; the app mapped $nloaded bundled files ($nplug plugins), all checked above; --self-test: no camera (3)"
echo ">> floor check OK"
