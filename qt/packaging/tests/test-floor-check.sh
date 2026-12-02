#!/usr/bin/env bash
# Tests for qt/packaging/floor-check.sh (issue #15).
#
#   test-floor-check.sh --unit    the trace parser and file roles; needs nothing
#   test-floor-check.sh --floor   the real check, against compiled fixture AppDirs,
#                                 inside the Ubuntu 24.04 floor named by
#                                 OBSBOT_FLOOR_ROOT; exits 77 (skipped) without it
#
# The --floor fixtures are real ELF files compiled with the host C compiler
# (against the host's newer GLib/glibc), so each failure is the one Ubuntu
# 24.04's own loader reports for a real binary.
set -uo pipefail

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# Absolute, symlinks resolved: the check finds floor-lib.sh and floor/ next to itself.
CHECK=${FLOOR_CHECK:-"$HERE/../floor-check.sh"}
[ -f "$CHECK" ] && [ -x "$CHECK" ] && CHECK=$(realpath -- "$CHECK") && [ -n "$CHECK" ] ||
    { echo "error: cannot find an executable check (FLOOR_CHECK=${FLOOR_CHECK:-})" >&2; exit 2; }
CC=${CC:-cc}
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }
done_() { echo "# $pass passed, $fail failed"; [ $fail -eq 0 ]; exit; }

case ${1:-} in
--unit)
    # shellcheck source=../floor-lib.sh
    . "$(dirname -- "$CHECK")/floor-lib.sh"
    tab=$'\t'
    # trace OUT_TEXT ERR_TEXT STATUS: run the parser; sets rc, paths, why.
    trace() {
        printf '%s' "$1" > "$T/o"; printf '%s' "$2" > "$T/e"
        parse_loader_trace "$T/o" "$T/e" "$3" "$T/p" 2> "$T/why"; rc=$?
        paths=$(cat "$T/p"); why=$(cat "$T/why")
    }
    good="${tab}linux-vdso.so.1 (0x00007ffd1)
${tab}libQt6Core.so.6 => /mnt/usr/bin/../lib/libQt6Core.so.6 (0x0000700000000000)
${tab}libglib-2.0.so.0 => /lib/x86_64-linux-gnu/libglib-2.0.so.0 (0x0000700000001000)
${tab}/mnt/usr/plugins/x/libqx.so (0x0000700000002000)
${tab}/lib64/ld-linux-x86-64.so.2 (0x0000700000003000)
"
    trace "$good" '' 0
    [ $rc -eq 0 ] && [ "$paths" = "/mnt/usr/bin/../lib/libQt6Core.so.6
/lib/x86_64-linux-gnu/libglib-2.0.so.0
/mnt/usr/plugins/x/libqx.so
/lib64/ld-linux-x86-64.so.2" ] && ok "a clean trace passes and lists every loaded object" || bad "clean trace" "rc=$rc paths=$paths why=$why"
    trace "$good" "undefined symbol: g_resources_has_children${tab}(/mnt/usr/plugins/x/libqx.so)" 0
    [ $rc -ne 0 ] && [[ $why == *g_resources_has_children* ]] && ok "an undefined symbol on stderr fails (exit status is 0)" || bad "undefined symbol" "rc=$rc why=$why"
    trace "$good" "/mnt/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libpulse.so.0: version \`PULSE_1' not found (required by /mnt/x)" 0
    [ $rc -ne 0 ] && [[ $why == *PULSE_1* ]] && ok "a missing symbol version fails" || bad "missing version" "rc=$rc why=$why"
    trace "${good}${tab}libnotthere.so.7 => not found
" '' 0
    [ $rc -ne 0 ] && [[ $why == *"libnotthere.so.7 => not found"* ]] && ok "a missing library fails" || bad "not found" "rc=$rc why=$why"
    trace "$good" '' 127
    [ $rc -ne 0 ] && [[ $why == *"status 127"* ]] && ok "a non-zero loader exit fails" || bad "exit status" "rc=$rc why=$why"
    trace '' '' 0
    [ $rc -ne 0 ] && [[ $why == *"no objects"* ]] && ok "an empty trace fails" || bad "empty trace" "rc=$rc why=$why"
    # late OUT_TEXT STATUS: run the late-load probe's parser; sets rc, paths, why.
    late() {
        printf '%s' "$1" > "$T/o"
        parse_late_load "$T/o" "$2" "$T/p" 2> "$T/why"; rc=$?
        paths=$(cat "$T/p"); why=$(cat "$T/why")
    }
    late $'LOADED /srv/floor-late-load.so\nLOADED /mnt/usr/bin/../lib/libQt6Core.so.6\nLOADED /lib/x86_64-linux-gnu/libc.so.6\nLOADED /mnt/usr/plugins/x/libqx.so\nOK\n' 0
    [ $rc -eq 0 ] && [ "$paths" = $'/srv/floor-late-load.so\n/mnt/usr/bin/../lib/libQt6Core.so.6\n/lib/x86_64-linux-gnu/libc.so.6\n/mnt/usr/plugins/x/libqx.so' ] &&
        ok "a probe run ending in OK passes and lists what loaded" || bad "probe ok" "rc=$rc paths=$paths why=$why"
    late $'FAIL /mnt/usr/plugins/x/libqx.so: undefined symbol: new_feature\n' 1
    [ $rc -ne 0 ] && [[ $why == *"undefined symbol: new_feature"* ]] && ok "a probe FAIL line fails with the loader's reason" || bad "probe fail" "rc=$rc why=$why"
    late $'LOADED /mnt/usr/plugins/x/libqx.so\n' 0
    [ $rc -ne 0 ] && [[ $why == *"did not finish"* ]] && ok "a probe run without OK fails" || bad "probe no OK" "rc=$rc why=$why"
    late $'garbage\nLOADED /x\nOK\n' 0
    [ $rc -ne 0 ] && [[ $why == *"unexpected output"* ]] && ok "unexpected lines in the probe's result file fail" || bad "probe stray line" "rc=$rc why=$why"
    for spec in 'lib:' '$ORIGIN:lib' ''; do
        got=$(floor_path_entries "$spec" | paste -sd'|' -)
        case $spec in 'lib:') want='lib|' ;; '$ORIGIN:lib') want='$ORIGIN|lib' ;; '') want='' ;; esac
        [ "$got" = "$want" ] && [ "$(floor_path_entries "$spec" | wc -l)" -eq $(( $(tr -cd : <<< "$spec" | wc -c) + 1 )) ] &&
            ok "search path '$spec' splits into every entry, empty ones included" || bad "split '$spec'" "got=$got"
    done
    late $'LOADED lib/x86_64-linux-gnu/libm.so.6\nOK\n' 0
    [ $rc -ne 0 ] && [[ $why == *"relative path"* ]] && ok "a library loaded by a relative name fails" || bad "probe relative" "rc=$rc why=$why"
    late $'LOADED /x\nOK\n' 124
    [ $rc -ne 0 ] && [[ $why == *"status 124"* ]] && ok "a probe run that timed out fails, even after OK" || bad "probe status" "rc=$rc why=$why"
    trace "${good}${tab}statically linked
" '' 0
    [ $rc -ne 0 ] && ok "an unrecognised line fails (default-deny)" || bad "unknown line" "rc=$rc"
    trace "${tab}libx.so => /mnt/usr/lib/lib x.so (0x1000)
" '' 0
    [ $rc -ne 0 ] && ok "a path with a space is not taken as a resolved object" || bad "space path" "rc=$rc paths=$paths"
    trace "${tab}libQt6Core.so.6 => /mnt/usr/lib/libQt6Core.so.6 (0x1000)" '' 0
    [ $rc -eq 0 ] && [ "$paths" = /mnt/usr/lib/libQt6Core.so.6 ] && ok "a last line without a newline is read" || bad "no final newline" "rc=$rc paths=$paths"

    roles=''
    for r in usr/bin/obsbot4linux usr/bin/other usr/plugins/a/libq.so usr/qml/QtQuick/libp.so usr/lib/libx.so.1 \
             usr/lib/sub/liby.so lib/libz.so usr/share/libw.so 'usr/plugins/a/lib q.so' usr/plugins/a/lib:q.so \
             "usr/plugins/a/lib${tab}q.so" $'usr/plugins/a/lib\nq.so'; do
        roles+="$(floor_role "$r") "
    done
    [ "$roles" = "exe unknown plugin plugin library library unknown unknown unsafe unsafe unsafe unsafe " ] &&
        ok "file roles: exe, plugins, libraries; unknown places and unsafe names refused" || bad "roles" "$roles"
    sys=''
    for p in /lib/x86_64-linux-gnu/libc.so.6 /lib64/ld-linux-x86-64.so.2 /usr/lib/x86_64-linux-gnu/libGL.so.1 /usr/lib64/x /srv/libq.so /tmp/x /mnt/usr/lib/x; do
        floor_system_path "$p" && sys+=y || sys+=n
    done
    [ "$sys" = yyyynnn ] && ok "system library locations recognised, others not" || bad "system paths" "$sys"
    # The --floor harness itself: a floor that is set but missing is an error.
    hout=$(OBSBOT_FLOOR_ROOT="$T/no-such-floor" bash "$0" --floor 2>&1); hrc=$?
    [ $hrc -eq 2 ] && [[ $hout == *"is not a directory"* ]] && ok "--floor with a missing floor fails (exit 2), not a skip" || bad "missing floor harness" "rc=$hrc $hout"
    done_ ;;
--floor) ;;
*) echo "usage: test-floor-check.sh --unit | --floor" >&2; exit 2 ;;
esac

FLOOR=${OBSBOT_FLOOR_ROOT:-}
if [ -z "$FLOOR" ]; then
    echo "SKIP: set OBSBOT_FLOOR_ROOT to an Ubuntu 24.04 floor (qt/packaging/floor/README.md)"; exit 77
fi
[ -d "$FLOOR" ] || { echo "error: OBSBOT_FLOOR_ROOT=$FLOOR is not a directory"; exit 2; }
FLOOR=$(CDPATH= cd -- "$FLOOR" && pwd) || { echo "error: cannot resolve OBSBOT_FLOOR_ROOT=$FLOOR"; exit 2; }
[ -f "$FLOOR/usr/bin/xvfb-run" ] || { echo "error: the display fixtures need the floor's /usr/bin/xvfb-run (as a mount point)"; exit 2; }
# A floor was given, so missing tools are a failure, not a skip.
command -v bwrap >/dev/null || { echo "error: OBSBOT_FLOOR_ROOT is set but bwrap is not installed"; exit 2; }
pkg-config --exists x11 gio-2.0 || { echo "error: OBSBOT_FLOOR_ROOT is set but the X11/GLib development files (pkg-config x11 gio-2.0) for the fixtures are missing"; exit 2; }

S="$T/src"; mkdir -p "$S"
cat > "$S/main.c" <<'EOF'
int base_fn(void);
int main(void) { return base_fn(); }
EOF
echo 'int base_fn(void) { return 0; }' > "$S/base.c"
cat > "$S/qok.c" <<'EOF'
#include <glib.h>
int base_fn(void);
int qok(void) { return g_str_has_prefix("ab", "a") + base_fn(); }
EOF
cat > "$S/qnewglib.c" <<'EOF'
int g_resources_has_children(const char *path);            /* GLib 2.84; the floor has 2.80 */
int qnew(void) { return g_resources_has_children("/x"); }   /* declared here: any GLib headers do */
EOF
cat > "$S/qnewc.c" <<'EOF'
#include <stddef.h>
void free_sized(void *, size_t);                             /* GLIBC_2.43; the floor has 2.39 */
void qnewc(void *p) { free_sized(p, 4); }
EOF
echo 'int x(void) { return 0; }' > "$S/x.c"
cat > "$S/fakepulse.c" <<'EOF'
const char *pa_get_library_version(void) { return "99"; }
EOF
printf 'PULSE_1 { global: pa_get_library_version; local: *; };\n' > "$S/pulse.map"
cat > "$S/qpulse.c" <<'EOF'
const char *pa_get_library_version(void);
const char *qpulse(void) { return pa_get_library_version(); }
EOF
cat > "$S/needsctx.c" <<'EOF'
int ctx_sym(void);                                           /* defined by the plugin that loads it */
int needsctx(void) { return ctx_sym(); }
EOF
cat > "$S/qctx.c" <<'EOF'
int needsctx(void);
int ctx_sym(void) { return 1; }
int qctx(void) { return needsctx(); }
EOF
GLIB_FLAGS=$(pkg-config --cflags --libs gio-2.0) || { echo "error: pkg-config cannot give the GLib (gio-2.0) build flags"; exit 2; }
cc_() { "$CC" "$@" || { echo "cannot compile fixture: $*"; exit 2; }; }
L="$T/link"; mkdir -p "$L" "$L/c243"
# free_sized at GLIBC_2.43, whatever the build host's own libc: a link-time
# stand-in for libc.so.6 that defines just that version (never shipped).
echo 'void free_sized(void *p, unsigned long n) { (void)p; (void)n; }' > "$S/c243.c"
printf 'GLIBC_2.43 { global: free_sized; local: *; };\n' > "$S/c243.map"
cc_ -shared -fPIC -nostdlib -o "$L/c243/libc.so.6" -Wl,-soname,libc.so.6 -Wl,--version-script="$S/c243.map" "$S/c243.c"
C243="$L/c243/libc.so.6"
# needs_243 FILE: the fixture really asks for free_sized@GLIBC_2.43.
needs_243() { readelf -W --dyn-syms "$1" | grep -q 'free_sized@GLIBC_2\.43' || { echo "error: fixture $1 does not need free_sized@GLIBC_2.43"; exit 2; }; }
cc_ -shared -fPIC -o "$L/libpulse.so.0" -Wl,-soname,libpulse.so.0 -Wl,--version-script="$S/pulse.map" "$S/fakepulse.c"
cc_ -shared -fPIC -o "$L/libnotthere.so.7" -Wl,-soname,libnotthere.so.7 "$S/x.c"
cc_ -shared -fPIC -o "$L/libneedsctx.so.1" -Wl,-soname,libneedsctx.so.1 "$S/needsctx.c"
PLUG_RP='-Wl,-rpath,$ORIGIN/../../lib'

# base_appdir NAME: executable + one bundled library + one good plugin.
base_appdir() {
    A="$T/AppDir.$1"; mkdir -p "$A/usr/bin" "$A/usr/lib" "$A/usr/plugins/ok"
    cc_ -shared -fPIC -o "$A/usr/lib/libbase.so.1" -Wl,-soname,libbase.so.1 "$S/base.c"
    cc_ -o "$A/usr/bin/obsbot4linux" "$S/main.c" -Wl,-rpath,'$ORIGIN/../lib' "$A/usr/lib/libbase.so.1"
    cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqok.so" "$S/qok.c" $PLUG_RP "$A/usr/lib/libbase.so.1" $GLIB_FLAGS
}
run() { out=$("$CHECK" "$@" 2>&1); rc=$?; }

base_appdir ok
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"the executable starts with eager binding; all 1 plugins open in the started app"* ]] && [[ $out == *"1 bundled libraries covered (0 "* ]] &&
    ok "a compatible AppDir passes" || bad "compatible AppDir" "rc=$rc $out"
ln -s "AppDir.ok" "$T/AppDir.link"
run --no-launch "$FLOOR" 2.39 "$T/AppDir.link"
[ $rc -eq 0 ] && ok "an AppDir given through a symlink is checked" || bad "symlinked AppDir" "rc=$rc $out"

base_appdir newglib
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqnew.so" "$S/qnewglib.c" $GLIB_FLAGS
readelf -d "$A/usr/plugins/ok/libqnew.so" | grep -qF '[libgio-2.0.so.0]' || { echo "error: newer-GLib fixture does not need libgio-2.0.so.0"; exit 2; }
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libqnew.so:"* ]] && [[ $out == *"undefined symbol: g_resources_has_children"* ]] &&
    ok "a plugin needing a newer GLib function fails, naming file and symbol" || bad "newer GLib symbol" "rc=$rc $out"

base_appdir pulse
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqpulse.so" "$S/qpulse.c" "$L/libpulse.so.0"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libqpulse.so:"* ]] && [[ $out == *"PULSE_1"* ]] &&
    ok "a plugin needing a newer PulseAudio symbol version fails" || bad "PULSE_1" "rc=$rc $out"

base_appdir newc
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqnewc.so" "$S/qnewc.c" "$C243"; needs_243 "$A/usr/plugins/ok/libqnewc.so"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"GLIBC_2.43"* ]] && [[ $out == *"libqnewc.so"* ]] &&
    ok "a plugin needing glibc 2.43 fails" || bad "GLIBC_2.43" "rc=$rc $out"

base_appdir missing
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqmiss.so" "$S/x.c" "$L/libnotthere.so.7"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"libqmiss.so:"* ]] && [[ $out == *"libnotthere.so.7: cannot open shared object file"* ]] && ok "a plugin needing a missing library fails" || bad "missing library" "rc=$rc $out"

base_appdir space
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libq new.so" "$S/qnewc.c"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libq new.so: path has whitespace"* ]] &&
    ok "a plugin path with a space is refused by name, not skipped" || bad "space in path" "rc=$rc $out"

base_appdir context
cp "$L/libneedsctx.so.1" "$A/usr/lib/"
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqctx.so" "$S/qctx.c" $PLUG_RP "$A/usr/lib/libneedsctx.so.1"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"2 bundled libraries covered (0 "* ]] &&
    ok "a library whose symbol its plugin provides passes (checked in the plugin's context)" || bad "plugin context" "rc=$rc $out"

# The app starts with one libprov.so.1 (via libbase); the plugin was linked
# against another with the same SONAME that alone has new_feature. When Qt opens
# the plugin in the running app, the startup copy is used: the plugin fails.
echo 'int common(void) { return 1; }' > "$S/prov-startup.c"
echo 'int common(void) { return 1; } int new_feature(void) { return 2; }' > "$S/prov-feature.c"
echo 'int new_feature(void); int qfeat(void) { return new_feature(); }' > "$S/qfeat.c"
echo 'int common(void); int base_fn(void) { return common() - 1; }' > "$S/base-prov.c"
base_appdir twoprov
mkdir -p "$A/usr/lib/startup" "$A/usr/lib/feature"
cc_ -shared -fPIC -o "$A/usr/lib/startup/libprov.so.1" -Wl,-soname,libprov.so.1 "$S/prov-startup.c"
cc_ -shared -fPIC -o "$A/usr/lib/feature/libprov.so.1" -Wl,-soname,libprov.so.1 "$S/prov-feature.c"
cc_ -shared -fPIC -o "$A/usr/lib/libbase.so.1" -Wl,-soname,libbase.so.1 -Wl,-rpath,'$ORIGIN/startup' "$S/base-prov.c" "$A/usr/lib/startup/libprov.so.1"
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqfeat.so" "$S/qfeat.c" -Wl,-rpath,'$ORIGIN/../../lib/feature' "$A/usr/lib/feature/libprov.so.1"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libqfeat.so:"* ]] && [[ $out == *"undefined symbol: new_feature"* ]] &&
    ok "a plugin is checked against the libraries the started app already has (two providers of one SONAME)" || bad "two providers" "rc=$rc $out"

# A plugin the app already loads at startup (under another path, via RUNPATH):
# dlopen returns that object; the check must still recognise the file.
base_appdir startplug
echo 'int qstart(void) { return 0; }' > "$S/qstart.c"
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqstart.so" -Wl,-soname,libqstart.so "$S/qstart.c"
cc_ -o "$A/usr/bin/obsbot4linux" "$S/main.c" -Wl,--no-as-needed -Wl,-rpath,'$ORIGIN/../lib:$ORIGIN/../plugins/ok' "$A/usr/lib/libbase.so.1" "$A/usr/plugins/ok/libqstart.so"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"all 2 plugins open in the started app"* ]] &&
    ok "a plugin already loaded at startup (another path to the same file) is recognised" || bad "plugin loaded at startup" "rc=$rc $out"

# A startup library that cannot initialise: one clear stop, not one error per plugin.
base_appdir ctorfail
printf '#include <stdlib.h>\n__attribute__((constructor)) static void boom(void) { abort(); }\nint base_fn(void) { return 0; }\n' > "$S/base-abort.c"
cc_ -shared -fPIC -o "$A/usr/lib/libbase.so.1" -Wl,-soname,libbase.so.1 "$S/base-abort.c"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"does not start in the plugin probe"* ]] && [[ $out != *"libqok.so:"* ]] &&
    ok "an app whose startup libraries fail to initialise stops once, before the plugins" || bad "startup constructor" "rc=$rc $out"

# A startup library whose constructor starts a helper process: the helper must
# run normally (not the probe), and the app's own result must stand.
base_appdir helper
printf '#include <stdlib.h>\n#include <sys/wait.h>\n__attribute__((constructor)) static void helper(void) { int s = system("exit 7"); if (!WIFEXITED(s) || WEXITSTATUS(s) != 7) abort(); }\nint base_fn(void) { return 0; }\n' > "$S/base-helper.c"
cc_ -shared -fPIC -o "$A/usr/lib/libbase.so.1" -Wl,-soname,libbase.so.1 "$S/base-helper.c"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"all 1 plugins open in the started app"* ]] &&
    ok "a helper process started at startup does not take over the probe" || bad "startup helper" "rc=$rc $out"

# The probe itself (floor/late-load.c), driven directly in the floor.
base_appdir probe
PR="$T/probe-srv"; mkdir -p "$PR"
cc_ -shared -fPIC -O2 -o "$PR/late.so" "$(dirname -- "$CHECK")/floor/late-load.c"
# in_floor CMD...: run CMD in the floor with the probe's settings; sets rc, out.
# PROBE_ENV: the probe's settings (a test may drop one).
PROBE_ENV=(LD_PRELOAD=/srv/late.so FLOOR_PLUGIN=/mnt/usr/plugins/ok/libqok.so FLOOR_OUT=/srv/result FLOOR_EXE=/mnt/usr/bin/obsbot4linux)
in_floor() {
    out=$(bwrap --unshare-all --die-with-parent --clearenv --ro-bind "$FLOOR" / --dev /dev --proc /proc \
        --tmpfs /tmp --ro-bind "$A" /mnt --bind "$PR" /srv --dir /tmp/cwd --chdir /tmp/cwd --setenv PATH /usr/bin:/bin \
        timeout -k 5 60 env "${PROBE_ENV[@]}" "$@" 2>&1); rc=$?
}
rm -f "$PR/result"; in_floor /bin/echo helper-ran
[ $rc -eq 0 ] && [ "$out" = helper-ran ] && [ ! -e "$PR/result" ] &&
    ok "the probe leaves any program but the app to run normally (no result written)" || bad "probe in a helper" "rc=$rc out=$out"
echo stale > "$PR/result"; in_floor /mnt/usr/bin/obsbot4linux
[ $rc -eq 2 ] && [[ $out == *"cannot create the result file"* ]] && [ "$(cat "$PR/result")" = stale ] &&
    ok "the probe refuses to overwrite an existing result (second writer)" || bad "probe second writer" "rc=$rc out=$out"
PROBE_ENV=(LD_PRELOAD=/srv/late.so FLOOR_OUT=/srv/result FLOOR_EXE=/mnt/usr/bin/obsbot4linux)  # no FLOOR_PLUGIN
rm -f "$PR/result"; in_floor /bin/echo helper-ran
[ $rc -eq 0 ] && [ "$out" = helper-ran ] && [ ! -e "$PR/result" ] &&
    ok "with incomplete settings, a program other than the app still runs normally" || bad "probe helper, incomplete" "rc=$rc out=$out"
rm -f "$PR/result"; in_floor /mnt/usr/bin/obsbot4linux
[ $rc -eq 2 ] && [[ $out == *"must all be set"* ]] && [ ! -e "$PR/result" ] &&
    ok "with incomplete settings, the app stops with a setup error" || bad "probe app, incomplete" "rc=$rc out=$out"
LONG=/mnt/$(printf 'x%.0s' $(seq 1 4100))
PROBE_ENV=(LD_PRELOAD=/srv/late.so "FLOOR_PLUGIN=$LONG" FLOOR_OUT=/srv/result FLOOR_EXE=/mnt/usr/bin/obsbot4linux)
rm -f "$PR/result"; in_floor /bin/echo helper-ran
[ $rc -eq 0 ] && [ "$out" = helper-ran ] && ok "with a too-long setting, a program other than the app still runs normally" || bad "probe helper, too long" "rc=$rc out=$out"
rm -f "$PR/result"; in_floor /mnt/usr/bin/obsbot4linux
[ $rc -eq 2 ] && [[ $out == *"too long"* ]] && ok "with a too-long setting, the app stops with a setup error" || bad "probe app, too long" "rc=$rc out=$out"
PROBE_ENV=(LD_PRELOAD=/srv/late.so FLOOR_PLUGIN=/mnt/usr/plugins/ok/libqok.so FLOOR_OUT=/srv/result FLOOR_EXE=/mnt/usr/bin/obsbot4linux)
rm -f "$PR/result"; in_floor /mnt/usr/bin/obsbot4linux
[ $rc -eq 0 ] && [ "$(tail -n 1 "$PR/result")" = OK ] && grep -qx 'LOADED /mnt/usr/plugins/ok/libqok.so' "$PR/result" &&
    ok "the probe opens the plugin in the app and writes its result" || bad "probe in the app" "rc=$rc out=$out"

# A plugin that needs a library by a relative path ("lib/…/libm.so.6"): it
# resolves against the working directory: refused for every bundled file
# before any run. (A relative "LOADED" name from the probe is the unit
# suite's case.) The same library by name passes.
echo 'double sqrt(double); double qrel(double x) { return sqrt(x); }' > "$S/qrel.c"
mkdir -p "$L/rel"
cc_ -shared -fPIC -o "$L/rel/libm.so.6" -Wl,-soname,lib/x86_64-linux-gnu/libm.so.6 "$S/x.c"
base_appdir relative
# The app itself already loads libm, as Qt apps do: the relative name must
# still fail, not resolve to the copy already loaded.
cc_ -o "$A/usr/bin/obsbot4linux" "$S/main.c" -Wl,--no-as-needed -Wl,-rpath,'$ORIGIN/../lib' "$A/usr/lib/libbase.so.1" -lm
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqrel.so" "$S/qrel.c" "$L/rel/libm.so.6"
readelf -d "$A/usr/plugins/ok/libqrel.so" | grep -qF '[lib/x86_64-linux-gnu/libm.so.6]' || { echo "error: relative-path fixture has no relative NEEDED"; exit 2; }
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libqrel.so: needs a library by a relative path"*"lib/x86_64-linux-gnu/libm.so.6"* ]] &&
    ok "a plugin needing a library by a relative path fails" || bad "relative path" "rc=$rc $out"
# The same need written as "../../lib/…": it resolves from the check's own
# directory and the library is already loaded, so only the static refusal of
# any path-named library catches it.
base_appdir parentrel
cc_ -o "$A/usr/bin/obsbot4linux" "$S/main.c" -Wl,--no-as-needed -Wl,-rpath,'$ORIGIN/../lib' "$A/usr/lib/libbase.so.1" -lm
mkdir -p "$L/prel"
cc_ -shared -fPIC -o "$L/prel/libm.so.6" -Wl,-soname,../../lib/x86_64-linux-gnu/libm.so.6 "$S/x.c"
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqrel.so" "$S/qrel.c" "$L/prel/libm.so.6"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/plugins/ok/libqrel.so: needs a library by a relative path"*"../../lib/x86_64-linux-gnu/libm.so.6"* ]] &&
    ok "a plugin needing a library by a parent-relative path fails, named" || bad "parent-relative path" "rc=$rc $out"
# Search paths: a relative or empty entry depends on the working directory;
# $ORIGIN-based and absolute entries do not.
base_appdir runpath
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqrp.so" "$S/x.c" -Wl,-rpath,'lib::$ORIGIN/../../lib'
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"libqrp.so: library search path has the relative entry 'lib'"* ]] && [[ $out == *"libqrp.so: library search path (lib::"*"has an empty entry"* ]] &&
    ok "a relative or empty library search path entry fails, named" || bad "relative runpath" "rc=$rc $out"
for rp in 'lib' '$ORIGIN:lib' '$ORIGIN:'; do
    base_appdir runpathlast
    cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqrp.so" "$S/x.c" -Wl,-rpath,"$rp"
    run --no-launch "$FLOOR" 2.39 "$A"
    [ $rc -eq 1 ] && [[ $out == *"libqrp.so: library search path"* ]] &&
        ok "a bad search path entry in last place fails ('$rp')" || bad "runpath last '$rp'" "rc=$rc $out"
done
base_appdir runpathok
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqrp.so" "$S/x.c" -Wl,-rpath,'$ORIGIN/../../lib:$ORIGIN'
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && ok "...\$ORIGIN search path entries pass" || bad "runpath ok" "rc=$rc $out"
SDK_RP=/home/qy/workspace/obsbot_device_2026_1_19/obsbot_device/build/rundir/RelWithDebInfo/lib
base_appdir runpathabs
cc_ -shared -fPIC -o "$A/usr/plugins/ok/libqrp.so" "$S/x.c" -Wl,-rpath,'/opt/vendor/lib:$ORIGIN'
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"libqrp.so: library search path has the absolute entry '/opt/vendor/lib'"* ]] &&
    ok "an absolute search path entry fails" || bad "absolute runpath" "rc=$rc $out"
base_appdir sdkrp
cc_ -shared -fPIC -o "$A/usr/lib/libdev.so.1.0.3" "$S/x.c" -Wl,-rpath,"$SDK_RP:\$ORIGIN"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && ok "...except the SDK's own entry in usr/lib/libdev.so.1.0.3" || bad "sdk runpath" "rc=$rc $out"
for look in usr/lib/libdev.so.1.0.0 usr/lib/libdev.so.d/libx.so; do
    base_appdir sdklook
    mkdir -p "$A/$(dirname "$look")"
    cc_ -shared -fPIC -o "$A/$look" "$S/x.c" -Wl,-rpath,"$SDK_RP:\$ORIGIN"
    run --no-launch "$FLOOR" 2.39 "$A"
    [ $rc -eq 1 ] && [[ $out == *"$look: library search path has the absolute entry"* ]] &&
        ok "...but not in another file ($look)" || bad "sdk lookalike $look" "rc=$rc $out"
done
base_appdir sdkother
cc_ -shared -fPIC -o "$A/usr/lib/libdev.so.1.0.3" "$S/x.c" -Wl,-rpath,'/home/builder/lib:$ORIGIN'
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"libdev.so.1.0.3: library search path has the absolute entry '/home/builder/lib'"* ]] &&
    ok "...nor another absolute entry in libdev.so.1.0.3" || bad "sdk other entry" "rc=$rc $out"
base_appdir relctl
cc_ -shared -fPIC -Wl,--no-as-needed -o "$A/usr/plugins/ok/libqrel.so" "$S/qrel.c" -lm
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && ok "...and the same plugin needing libm by name passes" || bad "relative control" "rc=$rc $out"

base_appdir stray
cp "$L/libnotthere.so.7" "$A/usr/lib/libstray.so.7"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"1 that nothing bundled loads, opened on their own: libstray.so.7"* ]] &&
    ok "a library nothing loads is checked on its own and reported" || bad "stray ok" "rc=$rc $out"
cp "$L/libneedsctx.so.1" "$A/usr/lib/"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"libneedsctx.so.1 (loaded by nothing bundled):"* ]] && [[ $out == *"ctx_sym"* ]] &&
    ok "...and fails when it does not load on its own" || bad "stray failing" "rc=$rc $out"

base_appdir unknown
mkdir -p "$A/usr/share/x"; cp "$L/libnotthere.so.7" "$A/usr/share/x/"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"usr/share/x/libnotthere.so.7: ELF outside"* ]] && ok "an ELF with no known loading context fails" || bad "unknown place" "rc=$rc $out"

base_appdir exebad
cc_ -shared -fPIC -o "$A/usr/lib/libbase.so.1" -Wl,-soname,libbase.so.1 "$S/base.c" "$S/qnewc.c" "$C243"; needs_243 "$A/usr/lib/libbase.so.1"
run --no-launch "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"executable does not load"* ]] && [[ $out == *"GLIBC_2.43"* ]] && [[ $out != *"libqok.so:"* ]] &&
    ok "an executable that does not load fails once, before the plugins" || bad "executable fails" "rc=$rc $out"

A="$T/AppDir.ok"
run --no-launch "$FLOOR" 2.40 "$A"
[ $rc -eq 2 ] && [[ $out == *"the floor has glibc 2.39, but the AppImage targets glibc 2.40"* ]] && ok "a floor with another glibc is refused" || bad "glibc mismatch" "rc=$rc $out"
# A system root that is not Ubuntu 24.04: just enough of the floor's own tools
# to run the identity check, with another os-release (whatever this host is).
O="$T/otheros"; mkdir -p "$O/usr/bin" "$O/usr/lib/x86_64-linux-gnu" "$O/usr/lib64" "$O/etc" "$O/dev" "$O/proc" "$O/tmp" "$O/mnt" "$O/srv"
ln -s usr/bin "$O/bin"; ln -s usr/lib "$O/lib"; ln -s usr/lib64 "$O/lib64"
cp -L "$FLOOR/usr/bin/dash" "$O/usr/bin/sh"; cp -L "$FLOOR/usr/bin/timeout" "$FLOOR/usr/bin/env" "$O/usr/bin/"
cp -L "$FLOOR/usr/lib/x86_64-linux-gnu/libc.so.6" "$O/usr/lib/x86_64-linux-gnu/"
cp -L "$FLOOR/usr/lib64/ld-linux-x86-64.so.2" "$O/usr/lib64/"
printf 'ID=fedora\nVERSION_ID=99\n' > "$O/etc/os-release"
run --no-launch "$O" 2.39 "$A"
[ $rc -eq 2 ] && [[ $out == *"is 'fedora 99', expected 'ubuntu 24.04'"* ]] && ok "a system that is not Ubuntu 24.04 is refused" || bad "wrong floor" "rc=$rc $out"
base_appdir cdpath
out=$(cd -- "$(dirname -- "$FLOOR")" && CDPATH=. "$CHECK" --no-launch "$(basename -- "$FLOOR")" 2.39 "$A" 2>&1); rc=$?
[ $rc -eq 0 ] && ok "a bare relative floor name works with CDPATH=. exported" || bad "cdpath" "rc=$rc $out"
run --no-launch "$T/nonexistent" 2.39 "$A"
[ $rc -eq 2 ] && [[ $out == *"floor system not found"* ]] && ok "a missing floor is an error" || bad "missing floor" "rc=$rc $out"
run "$FLOOR" 2.39
[ $rc -eq 2 ] && [[ $out == *usage* ]] && ok "missing arguments: usage, exit 2" || bad "usage" "rc=$rc $out"
mkdir -p "$T/AppDir.noexe/usr/lib"
run --no-launch "$FLOOR" 2.39 "$T/AppDir.noexe"
[ $rc -eq 2 ] && [[ $out == *"usr/bin/obsbot4linux not found"* ]] && ok "an AppDir without the executable is an error" || bad "no exe" "rc=$rc $out"

# --- the launch step, with a stand-in app that opens a real X window ------------
# The launch step: no AppRun here, so no window — it must fail, not pass.
FLOOR_LAUNCH_SECONDS=3 run "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"loader check OK"* ]] && [[ $out == *"exited before showing its window"* ]] &&
    ok "the launch step fails when the launcher cannot start" || bad "launch without AppRun" "rc=$rc $out"

cat > "$S/win.c" <<'EOF2'
#include <X11/Xlib.h>
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
int base_fn(void);
#include <signal.h>
int main(int argc, char **argv) {
#ifdef SELFTEST_HANGS
    if (argc > 1 && strcmp(argv[1], "--self-test") == 0) for (;;) pause();
#endif
    if (argc > 1 && strcmp(argv[1], "--self-test") == 0) return SELFTEST_RC;
#ifdef IGNORE_TERM
    signal(SIGTERM, SIG_IGN);
#endif
#ifdef NO_WINDOW
    return 1;                                /* crashes before showing a window */
#endif
#ifdef HANG
    sleep(LIFETIME);                         /* runs, never shows a window */
    return 0;
#endif
#ifdef WINDOW_AFTER_MS
    usleep(WINDOW_AFTER_MS * 1000);          /* shows its window late, but within the limit */
#endif
    Display *d = XOpenDisplay(0);
    if (!d) return 2;
    Window w = XCreateSimpleWindow(d, DefaultRootWindow(d), 0, 0, 400, 300, 0, 0, 0);
    XStoreName(d, w, "OBSBOT fixture");
    XMapWindow(d, w);
    XFlush(d);
#ifdef MAP_DATA                              /* keep a bundled data file mapped, as Qt does with fonts */
    int fd = open("/mnt/usr/share/fixture data.dat", O_RDONLY);
    if (fd < 0 || mmap(0, 4096, PROT_READ, MAP_PRIVATE, fd, 0) == MAP_FAILED) return 2;
#endif
    sleep(LIFETIME);
    return base_fn();
}
EOF2
# win_appdir NAME CFLAGS...: the base AppDir, its executable replaced by the window app.
win_appdir() {
    local name=$1; shift
    base_appdir "$name"
    cc_ -o "$A/usr/bin/obsbot4linux" "$S/win.c" "$@" -Wl,-rpath,'$ORIGIN/../lib' "$A/usr/lib/libbase.so.1" $(pkg-config --libs x11)
    printf '#!/bin/sh\nexec "$(dirname "$0")/usr/bin/obsbot4linux" "$@"\n' > "$A/AppRun"; chmod +x "$A/AppRun"
}
win_appdir live -DLIFETIME=60 -DSELFTEST_RC=3
FLOOR_LAUNCH_SECONDS=15 run "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"launch OK: main window shown; the app mapped 2 bundled files (0 plugins)"* ]] &&
    ok "a window that stays open passes the launch step" || bad "launch ok" "rc=$rc $out"
win_appdir dies -DLIFETIME=2 -DSELFTEST_RC=3    # outlives a window poll, not the 4 s wait
FLOOR_LAUNCH_SECONDS=15 run "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"was not running 4 seconds after its window appeared"* ]] &&
    ok "an app that dies soon after its window appears fails" || bad "launch then crash" "rc=$rc $out"
win_appdir early -DLIFETIME=60 -DSELFTEST_RC=3 -DNO_WINDOW
SECONDS=0; FLOOR_LAUNCH_SECONDS=60 run "$FLOOR" 2.39 "$A"; took=$SECONDS
[ $rc -eq 1 ] && [[ $out == *"the app exited before showing its window"* ]] && [ $took -lt 45 ] &&
    ok "an app that exits before its window is reported as such, without waiting out the limit" || bad "exit before window" "rc=$rc took=${took}s $out"
# The host's timeout is never used (only the floor's, inside the sandbox): a
# recording stand-in first on the host PATH must not be called.
HB="$T/hostbin"; mkdir -p "$HB"
printf '#!/bin/sh\necho called >> %q\nexit 99\n' "$HB/called" > "$HB/timeout"; chmod 755 "$HB/timeout"
for lim in 2.5 08 1000000 999999; do
    for var in FLOOR_LAUNCH_SECONDS FLOOR_SELFTEST_SECONDS; do
        # --no-launch: no limit is waited on, so the run stays short.
        out=$(PATH="$HB:$PATH" env "$var=$lim" "$CHECK" --no-launch "$FLOOR" 2.39 "$A" 2>&1); rc=$?
        if [ "$lim" = 999999 ]; then
            [ $rc -eq 0 ] && [[ $out == *">> floor check OK (launch test skipped"* ]] &&
                ok "$var='$lim' (the largest) is accepted" || bad "limit $var=$lim" "rc=$rc $out"
        else
            [ $rc -eq 2 ] && [[ $out == *"$var must be a whole number of seconds"* ]] &&
                ok "$var='$lim' is refused up front" || bad "limit $var=$lim" "rc=$rc $out"
        fi
    done
done
[ ! -e "$HB/called" ] && ok "the host's timeout is not used" || bad "host timeout used"
win_appdir hang -DLIFETIME=60 -DSELFTEST_RC=3 -DHANG
FLOOR_LAUNCH_SECONDS=3 run "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"did not appear within 3s"* ]] && ok "an app that runs without a window times out as such" || bad "window timeout" "rc=$rc $out"
# A window shown after 1.2 s must pass a 2 s limit, whatever fraction of a
# second the wait starts at (three runs).
win_appdir late -DLIFETIME=60 -DSELFTEST_RC=3 -DWINDOW_AFTER_MS=1200
late_ok=0
for _ in 1 2 3; do FLOOR_LAUNCH_SECONDS=2 run "$FLOOR" 2.39 "$A"; [ $rc -eq 0 ] && late_ok=$((late_ok + 1)); done
[ $late_ok -eq 3 ] && ok "a window shown after 1.2 s passes a 2 s limit (3 of 3 runs)" || bad "late window" "$late_ok of 3 passed; last: rc=$rc $out"
win_appdir data -DLIFETIME=60 -DSELFTEST_RC=3 -DMAP_DATA
mkdir -p "$A/usr/share"; head -c 4096 /dev/zero > "$A/usr/share/fixture data.dat"
FLOOR_LAUNCH_SECONDS=15 run "$FLOOR" 2.39 "$A"
[ $rc -eq 0 ] && ok "a bundled data file the app maps (name with a space) is not mistaken for unchecked code" || bad "mapped data file" "rc=$rc $out"
win_appdir selftest -DLIFETIME=60 -DSELFTEST_RC=0
FLOOR_LAUNCH_SECONDS=15 run "$FLOOR" 2.39 "$A"
[ $rc -eq 1 ] && [[ $out == *"--self-test exited 0, expected 3"* ]] && ok "an unexpected --self-test result fails" || bad "self-test result" "rc=$rc $out"
win_appdir stuck -DLIFETIME=600 -DSELFTEST_RC=3 -DSELFTEST_HANGS -DIGNORE_TERM
SECONDS=0; FLOOR_LAUNCH_SECONDS=15 FLOOR_SELFTEST_SECONDS=5 run "$FLOOR" 2.39 "$A"; took=$SECONDS
[ $rc -eq 1 ] && [[ $out == *"--self-test did not finish within 5s"* ]] && [ $took -lt 120 ] &&
    ok "a self-test that never returns, in an app that ignores TERM, ends the check as a failure" || bad "stuck app" "rc=$rc took=${took}s $out"

# --- display start-up, with a stand-in Xvfb ---------------------------------------
# Nothing is written to the floor: a test-local "bwrap" wrapper, first on the
# check's PATH, adds two read-only mounts inside the sandbox right after the
# floor's root mount: the stand-in over /usr/bin/Xvfb, and the floor's real
# Xvfb over /usr/bin/xvfb-run (a script the check never uses). The floor is
# given through a symlink here, and its Xvfb is checked unchanged afterwards.
REAL_BWRAP=$(command -v bwrap)
XS="$T/xstub"; mkdir -p "$XS/bin"
{
    echo '#!/bin/bash'
    echo 'args=()'
    echo 'while [ $# -gt 0 ]; do'
    echo '    if [ "$1" = --ro-bind ] && [ "${3:-}" = / ]; then'
    printf '        args+=(--ro-bind "$2" / --ro-bind %q /usr/bin/Xvfb --ro-bind "$2/usr/bin/Xvfb" /usr/bin/xvfb-run); echo used >> %q; shift 3; continue\n' "$XS/Xvfb" "$XS/used"
    echo '    fi'
    echo '    args+=("$1"); shift'
    echo 'done'
    printf 'exec %q "${args[@]}"\n' "$REAL_BWRAP"
} > "$XS/bin/bwrap"
chmod 755 "$XS/bin/bwrap"
stub_xvfb() { printf '#!/bin/sh\n%s\n' "$1" > "$XS/Xvfb"; chmod 755 "$XS/Xvfb"; }
ln -s -- "$FLOOR" "$T/floor-link"
xvfb_before=$(sha256sum < "$FLOOR/usr/bin/Xvfb"); links_before=$(stat -c %h "$FLOOR/usr/bin/Xvfb")
win_appdir slowx -DLIFETIME=60 -DSELFTEST_RC=3
stub_xvfb 'sleep 7; exec /usr/bin/xvfb-run "$@"'
rm -f "$XS/used"; PATH="$XS/bin:$PATH" FLOOR_LAUNCH_SECONDS=15 run "$T/floor-link" 2.39 "$A"
[ $rc -eq 0 ] && [[ $out == *"launch OK"* ]] && [ -s "$XS/used" ] && ok "a display that starts 7 s late is waited for" || bad "slow display" "rc=$rc $out"
# Silent: a real server on :98, paused once it answers, reached through :99's
# socket. The stub says so in the display log (shown by the check).
stub_xvfb '/usr/bin/xvfb-run :98 -nolisten tcp & p=$!; until xwininfo -root -display :98 >/dev/null 2>&1; do sleep 0.1; done; kill -STOP $p; ln -s X98 /tmp/.X11-unix/X99; echo "stub: display answered, now paused"; wait $p'
SECONDS=0; PATH="$XS/bin:$PATH" FLOOR_LAUNCH_SECONDS=15 run "$T/floor-link" 2.39 "$A"; took=$SECONDS
[ $rc -eq 2 ] && [[ $out == *"virtual display (Xvfb) did not answer"* ]] && [[ $out == *"stub: display answered, now paused"* ]] && [[ $out != *"window"* ]] && [ $took -lt 40 ] &&
    ok "a display that accepts connections but never answers stops the launch, as a display problem" || bad "silent display" "rc=$rc took=${took}s $out"
[ "$(sha256sum < "$FLOOR/usr/bin/Xvfb")" = "$xvfb_before" ] && [ "$(stat -c %h "$FLOOR/usr/bin/Xvfb")" = "$links_before" ] &&
    [ ! -e "$FLOOR/usr/bin/Xvfb.real" ] && ok "the display tests leave the floor's Xvfb untouched" || bad "floor Xvfb changed"

done_
