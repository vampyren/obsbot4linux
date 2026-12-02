#!/usr/bin/env bash
# Tests for qt/packaging/appdir-lib.sh (issue #15): SDK selection, host-library
# removal, orphan pruning, the AppRun hook guard and AppRun installation.
# Fixtures are real ELF files compiled with the host C compiler, so DT_NEEDED and
# DT_SONAME are exactly what readelf sees in a real AppDir.
set -uo pipefail

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LIB=${APPDIR_LIB:-"$HERE/../appdir-lib.sh"}
CC=${CC:-cc}
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
# shellcheck source=../appdir-lib.sh
. "$LIB"

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

echo 'void f(void){}' > "$T/f.c"
echo 'int main(void){return 0;}' > "$T/main.c"
# so OUT SONAME [deps...]: shared library with a SONAME, linked against deps
# (--no-as-needed: the fixtures call nothing, but must still record DT_NEEDED).
so() { local out=$1 soname=$2; shift 2; "$CC" -shared -fPIC -Wl,--no-as-needed -o "$out" -Wl,-soname,"$soname" "$T/f.c" "$@" ||
       { echo "cannot compile fixture $out"; exit 2; }; }
fresh_appdir() { A="$T/AppDir.$1"; mkdir -p "$A/usr/bin" "$A/usr/lib" "$A/usr/plugins/x"; }

# --- SDK selection -------------------------------------------------------------
SDK="$T/sdk"; mkdir -p "$SDK"
so "$SDK/libdev.so.1.0.3" libdev.so.1.0.3            # January build
so "$SDK/libdev.so.1.0.0" libdev.so.1.0.0            # May build, shipped alongside
cp "$SDK/libdev.so.1.0.0" "$SDK/libdev.so"           # the drop's default link name

fresh_appdir sdk
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c" "$SDK/libdev.so.1.0.3"
s=$(bundle_sdk "$A" "$SDK" 2>"$T/err"); rc=$?
files=$(ls "$A/usr/lib")
if [ $rc -eq 0 ] && [ "$s" = libdev.so.1.0.3 ] && [ "$files" = libdev.so.1.0.3 ]; then
    ok "bundles exactly the linked SDK build (1.0.3), not the drop's other one"
else bad "bundle linked SDK" "rc=$rc s=$s files=$files err=$(cat "$T/err")"; fi
cmp -s "$SDK/libdev.so.1.0.3" "$A/usr/lib/libdev.so.1.0.3" && ok "bundled SDK is the same bytes" || bad "SDK bytes"

assert_single_sdk "$A" libdev.so.1.0.3 2>/dev/null && ok "single SDK library passes" || bad "single SDK passes"
cp "$SDK/libdev.so.1.0.0" "$A/usr/lib/"
if assert_single_sdk "$A" libdev.so.1.0.3 2>"$T/err"; then bad "second SDK library must fail"
else grep -q 'libdev.so.1.0.0' "$T/err" && ok "a second SDK library fails, naming it" || bad "second SDK message" "$(cat "$T/err")"; fi

fresh_appdir nosdk
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c"
bundle_sdk "$A" "$SDK" >/dev/null 2>&1 && bad "binary without libdev must fail" || ok "binary linking no SDK fails"

fresh_appdir missing
mkdir -p "$T/sdk-old"; so "$T/sdk-old/libdev.so.1.0.3" libdev.so.1.0.3
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c" "$T/sdk-old/libdev.so.1.0.3"
mkdir -p "$T/sdk-new"; cp "$SDK/libdev.so.1.0.0" "$T/sdk-new/"
bundle_sdk "$A" "$T/sdk-new" >/dev/null 2>"$T/err" && bad "linked soname absent from SDK dir must fail" ||
    { grep -q 'links libdev.so.1.0.3' "$T/err" && ok "linked soname absent from the SDK dir fails" || bad "absent message" "$(cat "$T/err")"; }

# --- approved-SDK pin ------------------------------------------------------------
H103=$(sha256sum < "$SDK/libdev.so.1.0.3" | cut -d' ' -f1)
verify_approved_sdk "$SDK" libdev.so.1.0.3 "$H103" 2>/dev/null && ok "approved SDK with matching bytes passes" || bad "approved SDK passes"
if verify_approved_sdk "$SDK" libdev.so.1.0.3 0000 2>"$T/err"; then bad "different SDK bytes must fail"
else grep -q 'is not the approved OBSBOT SDK' "$T/err" && grep -q "found    sha256 $H103" "$T/err" &&
    ok "different SDK bytes fail, showing both hashes" || bad "different-bytes message" "$(cat "$T/err")"; fi
if verify_approved_sdk "$T/sdk-new" libdev.so.1.0.3 "$H103" 2>"$T/err"; then bad "missing approved SDK must fail"
else grep -q 'approved OBSBOT SDK libdev.so.1.0.3 not found' "$T/err" && ok "missing approved SDK fails clearly" || bad "missing message" "$(cat "$T/err")"; fi

# --- host-provided removal + orphan pruning --------------------------------------
# Chain like the real one: Qt Multimedia -> libpulse -> libpulsecommon -> libsndfile
# -> libFLAC -> libogg; libogg is also needed by a library we keep.
fresh_appdir prune
L="$A/usr/lib"
so "$L/libogg.so.0" libogg.so.0
so "$L/libFLAC.so.12" libFLAC.so.12 "$L/libogg.so.0"          # version not in any fixed list
so "$L/libsndfile.so.1" libsndfile.so.1 "$L/libFLAC.so.12"
so "$L/libpulsecommon-16.1.so" libpulsecommon-16.1.so "$L/libsndfile.so.1"
so "$L/libpulse.so.0" libpulse.so.0 "$L/libpulsecommon-16.1.so"
so "$L/libmp3lame.so.0" libmp3lame.so.0                       # orphan from the start
so "$L/libopus.so.0.9.1" libopus.so.0                         # file name != SONAME
so "$L/libglib-2.0.so.0" libglib-2.0.so.0
so "$L/libQt6Multimedia.so.6" libQt6Multimedia.so.6 "$L/libpulse.so.0" "$L/libglib-2.0.so.0"
so "$A/usr/plugins/x/libkeep.so" libkeep.so "$L/libogg.so.0" "$L/libopus.so.0.9.1"   # keeps ogg + opus
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c" "$L/libQt6Multimedia.so.6"

out=$(remove_host_provided "$A")
gone=1; for f in libglib-2.0.so.0 libpulse.so.0 libpulsecommon-16.1.so; do [ -e "$L/$f" ] && gone=0; done
[ $gone -eq 1 ] && [[ $out == *"removed libpulsecommon-16.1.so"* ]] &&
    ok "host-provided GLib + PulseAudio client removed (versioned pulsecommon too)" || bad "host-provided removal" "$out; $(ls "$L")"

out=$(prune_orphans "$A")
left=$(ls "$L" | tr '\n' ' ')
if [ ! -e "$L/libsndfile.so.1" ] && [ ! -e "$L/libFLAC.so.12" ] && [ ! -e "$L/libmp3lame.so.0" ]; then
    ok "orphan chain pruned to a fixpoint, incl. an unlisted soname version (libFLAC.so.12)"
else bad "orphan chain pruned" "left: $left"; fi
if [ -e "$L/libogg.so.0" ] && [ -e "$L/libopus.so.0.9.1" ] && [[ $out == *"keeping libogg.so.0"* ]]; then
    ok "libraries still needed are kept and reported (matched by SONAME, not file name)"
else bad "still-needed kept" "left: $left out: $out"; fi
[ -e "$L/libQt6Multimedia.so.6" ] && ok "non-candidate libraries untouched" || bad "non-candidate untouched"

# Candidates that only need each other (a cycle) are unreachable: removed.
# A chain hanging off a kept library is kept whole (libkeep2 -> vorbisenc -> vorbis).
fresh_appdir cycle
L="$A/usr/lib"
so "$L/libmp3lame.so.0" libmp3lame.so.0
so "$L/libmpg123.so.0" libmpg123.so.0 "$L/libmp3lame.so.0"
so "$L/libmp3lame.so.0" libmp3lame.so.0 "$L/libmpg123.so.0"     # now a true cycle
so "$L/libvorbis.so.0" libvorbis.so.0
so "$L/libvorbisenc.so.2" libvorbisenc.so.2 "$L/libvorbis.so.0"
so "$A/usr/plugins/x/libkeep2.so" libkeep2.so "$L/libvorbisenc.so.2"
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c"
readelf -dW "$L/libmp3lame.so.0" | grep -q 'libmpg123.so.0' || bad "cycle fixture is not cyclic (test would prove nothing)"
out=$(prune_orphans "$A")
[ ! -e "$L/libmp3lame.so.0" ] && [ ! -e "$L/libmpg123.so.0" ] &&
    ok "candidates that only need each other are removed" || bad "cycle removed" "$out; $(ls "$L")"
[ -e "$L/libvorbisenc.so.2" ] && [ -e "$L/libvorbis.so.0" ] &&
    ok "chain reached through a kept candidate is kept whole" || bad "chain kept" "$out; $(ls "$L")"

# Two files with one SONAME (a copy, and a symlink to a versioned file): all of
# them go when unneeded, and none of them acts as a root keeping its deps.
fresh_appdir dupes
L="$A/usr/lib"
so "$L/libFLAC.so.12" libFLAC.so.12
so "$L/libsndfile.so.1.0.37" libsndfile.so.1 "$L/libFLAC.so.12"
cp "$L/libsndfile.so.1.0.37" "$L/libsndfile.so.1"
so "$L/libopus.so.0.10.0" libopus.so.0
ln -s libopus.so.0.10.0 "$L/libopus.so.0"
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c"
out=$(prune_orphans "$A")
left=$(ls -A "$L" | tr '\n' ' ')
[ -z "$left" ] && ok "every file and symlink of an unneeded SONAME removed, deps too" || bad "duplicate SONAME pruning" "left: $left out: $out"
fresh_appdir dupes-kept
L="$A/usr/lib"
so "$L/libsndfile.so.1.0.37" libsndfile.so.1
cp "$L/libsndfile.so.1.0.37" "$L/libsndfile.so.1"
so "$A/usr/plugins/x/libuser.so" libuser.so "$L/libsndfile.so.1"
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c"
prune_orphans "$A" >/dev/null
[ -e "$L/libsndfile.so.1" ] && [ -e "$L/libsndfile.so.1.0.37" ] && ok "a needed SONAME keeps all its files" || bad "needed SONAME kept" "$(ls "$L")"

# Roots are found by ELF content, not by name or folder: a helper program in
# usr/libexec (no .so name, not in usr/bin) keeps what it needs.
fresh_appdir libexec
L="$A/usr/lib"; mkdir -p "$A/usr/libexec"
so "$L/libopus.so.0" libopus.so.0
"$CC" -Wl,--no-as-needed -o "$A/usr/libexec/helper" "$T/main.c" "$L/libopus.so.0"
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c"
printf 'libopus.so.0 is mentioned here but this is not an ELF\n' > "$A/usr/libexec/notes"
prune_orphans "$A" >/dev/null
[ -e "$L/libopus.so.0" ] && ok "a helper outside usr/bin with no .so name still keeps its libraries" ||
    bad "libexec helper root" "$(ls "$L")"

# --- host-library symbols (GLib does not version its symbols) ---------------------
# Fake build-host GLib exporting an old and a new function; bundled "Qt" calls both,
# references a third weakly, and gets a fourth from a bundled library.
H="$T/hostsym"; mkdir -p "$H"
cat > "$H/glib.c" <<'C'
void g_old(void){} void g_new(void){} void g_weakly(void){} void g_shadowed(void){}
C
cat > "$H/qt.c" <<'C'
void g_old(void); void g_new(void); void g_shadowed(void);
extern void g_weakly(void) __attribute__((weak));
void qt_entry(void){ g_old(); g_new(); g_shadowed(); if (g_weakly) g_weakly(); }
C
echo 'void g_shadowed(void){}' > "$H/shadow.c"
fresh_appdir hostsym
L="$A/usr/lib"
"$CC" -shared -fPIC -o "$L/libglib-2.0.so.0" -Wl,-soname,libglib-2.0.so.0 "$H/glib.c" || exit 2
"$CC" -shared -fPIC -o "$L/libshadow.so.1" -Wl,-soname,libshadow.so.1 "$H/shadow.c" || exit 2
"$CC" -shared -fPIC -Wl,--no-as-needed -o "$L/libQt6Core.so.6" -Wl,-soname,libQt6Core.so.6 "$H/qt.c" \
      "$L/libshadow.so.1" "$L/libglib-2.0.so.0" || exit 2
"$CC" -Wl,--no-as-needed -Wl,-rpath-link,"$L" -o "$A/usr/bin/obsbot4linux" "$T/main.c" "$L/libQt6Core.so.6" || exit 2
record_host_exports "$A" "$H/exports"
grep -qx 'libglib-2.0.so.0 g_new' "$H/exports" && ok "build-host GLib exports recorded by soname" || bad "exports recorded" "$(cat "$H/exports")"
remove_host_provided "$A" >/dev/null
{ echo '# reference: Test floor (GLib 2.old)'; echo 'libglib-2.0.so.0 g_old'; } > "$H/ref-old"
{ cat "$H/ref-old"; echo 'libglib-2.0.so.0 g_new'; } > "$H/ref-new"
out=$(check_host_symbols "$A" "$H/exports" "$H/ref-new" 2>&1) &&
    [[ $out == *"check OK: 2 symbols"* ]] &&
    ok "payload whose GLib calls the floor provides passes (weak + bundled-defined not counted)" || bad "floor passes" "$out"
if out=$(check_host_symbols "$A" "$H/exports" "$H/ref-old" 2>&1); then bad "symbol newer than the floor must fail" "$out"
else [[ $out == *"usr/lib/libQt6Core.so.6: needs g_new from libglib-2.0.so.0, which Test floor (GLib 2.old) does not provide"* ]] &&
    [[ $out != *g_weakly* ]] && [[ $out != *g_shadowed* ]] &&
    ok "a GLib symbol the floor lacks fails, naming file, symbol and library" || bad "newer symbol message" "$out"; fi
: > "$H/empty"
check_host_symbols "$A" "$H/empty" "$H/ref-new" >/dev/null 2>&1 && bad "no recorded exports must fail" ||
    ok "missing recorded exports fail closed"
grep -v libglib "$H/exports" > "$H/exports-other"; echo 'libgio-2.0.so.0 g_unrelated' >> "$H/exports-other"
if out=$(check_host_symbols "$A" "$H/exports-other" "$H/ref-new" 2>&1); then bad "needed host lib without recorded exports must fail" "$out"
else [[ $out == *"needs host library libglib-2.0.so.0, whose symbols were not recorded"* ]] &&
    ok "a needed host library with no recorded exports fails closed" || bad "unrecorded host lib message" "$out"; fi
check_host_symbols "$A" "$H/exports" "$H/nonexistent" >/dev/null 2>&1 && bad "missing reference must fail" ||
    ok "missing reference list fails"

# A failed SDK copy stops bundle_sdk (it runs inside $(...), where set -e does not).
fresh_appdir copyfail
mkdir -p "$T/sdk-locked"; so "$T/sdk-locked/libdev.so.1.0.3" libdev.so.1.0.3
"$CC" -Wl,--no-as-needed -o "$A/usr/bin/obsbot4linux" "$T/main.c" "$T/sdk-locked/libdev.so.1.0.3"
chmod 000 "$T/sdk-locked/libdev.so.1.0.3"
if [ "$(id -u)" -eq 0 ]; then
    echo "skip - unreadable-SDK case (running as root)"
else
    s=$(bundle_sdk "$A" "$T/sdk-locked" 2>"$T/err"); rc=$?
    [ $rc -ne 0 ] && [ -z "$s" ] && grep -q 'could not copy libdev.so.1.0.3' "$T/err" &&
        ok "an SDK copy failure fails bundle_sdk" || bad "SDK copy failure" "rc=$rc s=$s err=$(cat "$T/err")"
fi
chmod 644 "$T/sdk-locked/libdev.so.1.0.3"

# --- AppRun hook guard + install ---------------------------------------------------
fresh_appdir hooks
ln -s usr/bin/obsbot4linux "$A/AppRun"
check_no_apprun_hooks "$A" && ok "plain AppRun symlink accepted" || bad "plain symlink accepted"
mkdir "$A/apprun-hooks"
check_no_apprun_hooks "$A" 2>/dev/null && bad "apprun-hooks/ must be refused" || ok "apprun-hooks/ refused"
rmdir "$A/apprun-hooks"; : > "$A/AppRun.wrapped"
check_no_apprun_hooks "$A" 2>/dev/null && bad "AppRun.wrapped must be refused" || ok "AppRun.wrapped refused"
rm -f "$A/AppRun.wrapped" "$A/AppRun"; printf '#!/bin/sh\n' > "$A/AppRun"
check_no_apprun_hooks "$A" 2>/dev/null && bad "non-symlink AppRun must be refused" || ok "non-symlink AppRun refused"

fresh_appdir install
ln -s usr/bin/obsbot4linux "$A/AppRun"
install_apprun "$A" "$HERE/../AppRun" 2.39 && [ ! -L "$A/AppRun" ] && [ -x "$A/AppRun" ] &&
    grep -q "^GLIBC_REQUIRED='2.39'\$" "$A/AppRun" && ok "AppRun installed with the requirement embedded" ||
    bad "install_apprun" "$(head -20 "$A/AppRun")"
printf '#!/bin/sh\necho no placeholder\n' > "$T/bad-template"
install_apprun "$A" "$T/bad-template" 2.39 2>/dev/null && bad "template without placeholder must fail" ||
    ok "template without the placeholder fails"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
