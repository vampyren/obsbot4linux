#!/usr/bin/env bash
# Tests for qt/packaging/AppRun (issue #15): the offline startup pre-check.
# Builds a fake AppDir whose "binary" is a shell stub, and puts stub getconf /
# ldd / notify-send first on PATH so each loader outcome is deterministic.
set -uo pipefail

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APPRUN=${APPRUN:-"$HERE/../AppRun"}
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

# Fake AppDir — with a space in its path, as an extracted AppImage may have.
A="$T/my apps/squashfs-root"
mkdir -p "$A/usr/bin" "$A/usr/plugins/platforms" "$T/stub"
sed "s/@GLIBC_REQUIRED@/2.39/" "$APPRUN" > "$A/AppRun"
chmod +x "$A/AppRun"
cat > "$A/usr/bin/obsbot4linux" <<'EOF'
#!/bin/sh
echo "LAUNCHED args=[$*] APPDIR=[$APPDIR]"
exit 42
EOF
chmod +x "$A/usr/bin/obsbot4linux"
: > "$A/usr/plugins/platforms/libqxcb.so"
: > "$A/usr/plugins/platforms/libqoffscreen.so"     # bundled, like the real AppImage

# Stubs. FAKE_GLIBC empty => getconf fails (non-glibc host).
# ldd output comes from $T/ldd-bin (main binary) and $T/ldd-xcb (xcb plugin).
cat > "$T/stub/getconf" <<'EOF'
#!/bin/sh
[ -n "$FAKE_GLIBC" ] || exit 1
echo "glibc $FAKE_GLIBC"
EOF
cat > "$T/stub/ldd" <<EOF
#!/bin/sh
echo "\$1" >> "$T/ldd-calls"
case \$1 in
    *libqxcb.so) cat "$T/ldd-xcb" 2>/dev/null ;;
    *)           cat "$T/ldd-bin" 2>/dev/null ;;
esac
exit 0
EOF
cat > "$T/stub/notify-send" <<EOF
#!/bin/sh
echo "\$*" >> "$T/notified"
EOF
chmod +x "$T/stub/"*

# run [env assignments...] -- [AppRun args...]: sets rc, out, err
run() {
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
    shift
    rm -f "$T/ldd-calls" "$T/notified"
    out=$(env -i HOME="$T" PATH="$T/stub:/usr/bin:/bin" FAKE_GLIBC=2.39 "${envs[@]}" \
          "$A/AppRun" "$@" 2>"$T/err" </dev/null); rc=$?
    err=$(cat "$T/err")
}
clean_ldd() { printf '\tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0)\n' > "$T/ldd-bin"; cp "$T/ldd-bin" "$T/ldd-xcb"; }

# 1. Compatible host: launches the binary with args, exit code passes through,
#    APPDIR is exported (main.cpp's xcb steering keys off it).
clean_ldd
run -- --wait-ms 10 "two words"
if [ $rc -eq 42 ] && [ "$out" = "LAUNCHED args=[--wait-ms 10 two words] APPDIR=[$A]" ] && [ -z "$err" ]; then
    ok "compatible host launches with args, exit status and APPDIR"
else bad "compatible host launches" "rc=$rc out=$out err=$err"; fi

# 2. Host glibc older than required: refuses before ldd, names both versions.
clean_ldd
run FAKE_GLIBC=2.35 --
if [ $rc -eq 127 ] && [[ $err == *"needs glibc 2.39 or newer; this system has glibc 2.35"* ]] &&
   [[ $out != *LAUNCHED* ]] && [ ! -e "$T/ldd-calls" ]; then
    ok "old glibc refused with both versions, no launch"
else bad "old glibc refused" "rc=$rc out=$out err=$err"; fi

# 3. Version compare is numeric: 2.4 is older than 2.39, 2.40 is newer.
run FAKE_GLIBC=2.4 --;  [ $rc -eq 127 ] && ok "glibc 2.4 < 2.39 refused" || bad "2.4 refused" "rc=$rc"
run FAKE_GLIBC=2.40 --; [ $rc -eq 42 ]  && ok "glibc 2.40 >= 2.39 launches" || bad "2.40 launches" "rc=$rc err=$err"

# 4. Host GLib missing: refused, names the library and the CachyOS/Arch package.
clean_ldd
printf '\tlibglib-2.0.so.0 => not found\n\tlibc.so.6 => /lib/libc.so.6 (0x0)\n' > "$T/ldd-bin"
run --
if [ $rc -eq 127 ] && [[ $err == *"Missing system library: libglib-2.0.so.0"* ]] &&
   [[ $err == *"sudo pacman -S glib2"* ]] && [[ $out != *LAUNCHED* ]]; then
    ok "missing host GLib refused with install hint"
else bad "missing GLib refused" "rc=$rc out=$out err=$err"; fi

# 4b. Host PulseAudio client missing: refused with its package names.
clean_ldd
printf '\tlibpulse.so.0 => not found\n' > "$T/ldd-bin"
run --
[ $rc -eq 127 ] && [[ $err == *"Missing system library: libpulse.so.0"* ]] && [[ $err == *"pacman -S libpulse"* ]] &&
    ok "missing host PulseAudio client refused with install hint" || bad "missing libpulse refused" "rc=$rc err=$err"
printf '\tlibglib-2.0.so.0 => not found\n\tlibc.so.6 => /lib/libc.so.6 (0x0)\n' > "$T/ldd-bin"
run --

# 5. Stderr is not a terminal here, so a desktop notification is sent too.
[ -s "$T/notified" ] && grep -q "Missing system library libglib-2.0.so.0" "$T/notified" &&
    ok "desktop notification when no terminal" || bad "desktop notification" "$(cat "$T/notified" 2>/dev/null)"

# 6. A loader version error (real glibc ldd format) is reported per bundled file,
#    duplicates collapsed, path shown relative to the AppDir.
clean_ldd
cat > "$T/ldd-bin" <<EOF
$A/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libc.so.6: version \`GLIBC_2.43' not found (required by $A/usr/bin/../lib/libglib-2.0.so.0)
$A/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libstdc++.so.6: version \`GLIBCXX_3.4.30' not found (required by $A/usr/lib/libdev.so.1)
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0)
EOF
cp "$T/ldd-bin" "$T/ldd-xcb"
mkdir -p "$A/usr/lib"; : > "$A/usr/lib/libglib-2.0.so.0"
run --
n=$(grep -c "glibc is too old" <<< "$err")
if [ $rc -eq 127 ] && [ "$n" = 1 ] && [[ $err == *"usr/lib/libglib-2.0.so.0 needs GLIBC_2.43"* ]] &&
   [[ $err == *"libstdc++.so.6 lacks GLIBCXX_3.4.30 (needed by usr/lib/libdev.so.1)"* ]]; then
    ok "loader version errors reported, deduplicated, relative paths"
else bad "loader version errors" "rc=$rc n=$n err=$err"; fi
rm -f "$A/usr/lib/libglib-2.0.so.0"

# 7. xcb plugin deps are checked for a GUI launch...
clean_ldd
printf '\tlibxcb-cursor.so.0 => not found\n' > "$T/ldd-xcb"
run --
[ $rc -eq 127 ] && [[ $err == *"libxcb-cursor.so.0"* ]] && [[ $err == *"xcb-util-cursor"* ]] &&
    ok "missing xcb plugin dependency refused for GUI launch" || bad "xcb dep refused" "rc=$rc err=$err"
run QT_QPA_PLATFORM=wayland --        # main.cpp steers wayland -> xcb in the AppImage
[ $rc -eq 127 ] && ok "QT_QPA_PLATFORM=wayland still checks xcb (steered)" || bad "wayland steered to xcb" "rc=$rc"

# 8. ...but only for a plain launch: any argument, or a non-xcb platform in the
#    environment, skips the xcb check (no false refusal; Qt reports xcb itself).
run -- --self-test
[ $rc -eq 42 ] && ok "--self-test skips the xcb check" || bad "--self-test skips xcb" "rc=$rc err=$err"
run -- --help
[ $rc -eq 42 ] && ok "--help skips the xcb check" || bad "--help skips xcb" "rc=$rc err=$err"
run -- -platform offscreen
[ $rc -eq 42 ] && ok "-platform offscreen skips the xcb check" || bad "-platform offscreen" "rc=$rc err=$err"
run -- --wait-ms 3000
[ $rc -eq 42 ] && ok "any argument skips the xcb check (no argument re-parsing)" || bad "args skip xcb" "rc=$rc err=$err"
run QT_QPA_PLATFORM=offscreen --
[ $rc -eq 42 ] && ok "QT_QPA_PLATFORM=offscreen skips the xcb check" || bad "offscreen skips xcb" "rc=$rc err=$err"
run OBSBOT_QT_PLATFORM=wayland --
[ $rc -eq 42 ] && ok "OBSBOT_QT_PLATFORM=wayland override skips the xcb check" || bad "override skips xcb" "rc=$rc err=$err"
grep -q libqxcb "$T/ldd-calls" && bad "xcb plugin was inspected under an override" || ok "xcb plugin not inspected under an override"
run OBSBOT_QT_PLATFORM=xcb QT_QPA_PLATFORM=offscreen --
[ $rc -eq 127 ] && ok "OBSBOT_QT_PLATFORM=xcb beats QT_QPA_PLATFORM" || bad "OBSBOT_QT_PLATFORM=xcb" "rc=$rc"
# The main binary's own libraries are still checked with arguments.
printf '\tlibglib-2.0.so.0 => not found\n' > "$T/ldd-bin"
run -- --self-test
[ $rc -eq 127 ] && [[ $err == *libglib-2.0.so.0* ]] && ok "binary's libraries are checked even with arguments" || bad "binary check with args" "rc=$rc"
clean_ldd

# 9. Undeterminable host (getconf fails: not glibc) falls through to a normal launch.
printf '\tlibglib-2.0.so.0 => not found\n' > "$T/ldd-bin"
run FAKE_GLIBC= --
[ $rc -eq 42 ] && ok "non-glibc host: no preflight, normal launch" || bad "non-glibc launches" "rc=$rc err=$err"

# 10. Bypass switch.
run OBSBOT4LINUX_SKIP_PREFLIGHT=1 --
[ $rc -eq 42 ] && [ ! -e "$T/ldd-calls" ] && ok "OBSBOT4LINUX_SKIP_PREFLIGHT=1 bypasses the check" || bad "bypass" "rc=$rc"

# 11. Unsubstituted placeholder (a dev run of the raw script) skips only the
#     version gate, not the loader check.
sed 's/^GLIBC_REQUIRED=.*/GLIBC_REQUIRED='"'"'@GLIBC_REQUIRED@'"'"'/' "$APPRUN" > "$A/AppRun"
clean_ldd
run FAKE_GLIBC=2.10 --
[ $rc -eq 42 ] && ok "unsubstituted placeholder skips the version gate" || bad "placeholder" "rc=$rc err=$err"

# 12. xcb is checked only when it is the SOLE platform: Qt falls back through a list.
clean_ldd
printf '\tlibxcb-cursor.so.0 => not found\n' > "$T/ldd-xcb"
run QT_QPA_PLATFORM='xcb;offscreen' --
[ $rc -eq 42 ] && ok "QT_QPA_PLATFORM=xcb;offscreen leaves the fallback to Qt" || bad "xcb list" "rc=$rc err=$err"
run OBSBOT_QT_PLATFORM='xcb;offscreen' --
[ $rc -eq 42 ] && ok "OBSBOT_QT_PLATFORM list also leaves the fallback to Qt" || bad "override list" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcb:dpi=96;offscreen' --
[ $rc -eq 42 ] && ok "a list starting with xcb:options also leaves the fallback to Qt" || bad "xcb:opts list" "rc=$rc err=$err"
# A list whose other entries have no bundled plugin is no fallback at all.
run OBSBOT_QT_PLATFORM='xcb;wayland' --
[ $rc -eq 127 ] && ok "xcb;wayland without a bundled wayland plugin is still checked" || bad "xcb;wayland" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcb;' --
[ $rc -eq 127 ] && ok "'xcb;' (empty second entry) is still checked" || bad "xcb;" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcb;xcb:dpi=96' --
[ $rc -eq 127 ] && ok "a list of only xcb entries is still checked" || bad "xcb;xcb" "rc=$rc err=$err"
run QT_QPA_PLATFORM='offscreen;xcb' --
[ $rc -eq 42 ] && ok "offscreen first: xcb never needed" || bad "offscreen;xcb" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcb:dpi=96' --
[ $rc -eq 127 ] && ok "xcb with options is still checked" || bad "xcb options" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcb;Offscreen' --
[ $rc -eq 42 ] && ok "QT_QPA_PLATFORM=xcb;Offscreen: platform names match regardless of case" || bad "xcb;Offscreen" "rc=$rc err=$err"
run OBSBOT_QT_PLATFORM='XCB;OFFSCREEN' --
[ $rc -eq 42 ] && ok "OBSBOT_QT_PLATFORM=XCB;OFFSCREEN: same, through the override" || bad "XCB;OFFSCREEN" "rc=$rc err=$err"
run QT_QPA_PLATFORM='XCB' --
[ $rc -eq 127 ] && ok "QT_QPA_PLATFORM=XCB alone is still checked" || bad "XCB" "rc=$rc err=$err"
run QT_QPA_PLATFORM='xcbfoo' --
[ $rc -eq 42 ] && ok "a platform merely starting with 'xcb' is not xcb" || bad "xcbfoo" "rc=$rc err=$err"

# 13. A too-old host library (not glibc) names the package to update.
clean_ldd
cat > "$T/ldd-bin" <<EOF
$A/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libpulse.so.0: version \`PULSE_1' not found (required by $A/usr/lib/libQt6Multimedia.so.6)
$A/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libstdc++.so.6: version \`GLIBCXX_3.4.33' not found (required by $A/usr/bin/obsbot4linux)
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0)
EOF
run --
if [ $rc -eq 127 ] && [[ $err == *"libpulse.so.0 lacks PULSE_1"* ]] && [[ $err == *"sudo apt install libpulse0"* ]] &&
   [[ $err == *"libstdc++.so.6 lacks GLIBCXX_3.4.33"* ]] && [[ $err == *"sudo pacman -S gcc-libs"* ]] &&
   [[ $err == *"It needs a newer version"* ]]; then
    ok "too-old PulseAudio / libstdc++ name the package to update"
else bad "too-old guidance" "rc=$rc err=$err"; fi

# 14. Every glibc library gets the glibc advice (it cannot be updated alone).
clean_ldd
cat > "$T/ldd-bin" <<EOF
$A/usr/bin/obsbot4linux: /lib/x86_64-linux-gnu/libresolv.so.2: version \`GLIBC_2.41' not found (required by $A/usr/bin/obsbot4linux)
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0)
EOF
run --
[ $rc -eq 127 ] && [[ $err == *"glibc is too old"* ]] && [[ $err != *"It needs a newer version"* ]] &&
    ok "libresolv's GLIBC tag gets the glibc advice" || bad "libresolv glibc advice" "rc=$rc err=$err"
# The rule is the tag, not a list of library names: a table of real shapes.
for lib in libcrypt.so.1 ld64.so.2 libnss_files.so.2 libmvec.so.1 libc_malloc_debug.so.0; do
    clean_ldd
    printf '%s: /lib/%s: version `GLIBC_2.41'"'"' not found (required by %s)\n' "$A/usr/bin/obsbot4linux" "$lib" "$A/usr/bin/obsbot4linux" > "$T/ldd-bin"
    run --
    [ $rc -eq 127 ] && [[ $err == *"glibc is too old"* ]] && [[ $err != *"It needs a newer version"* ]] &&
        ok "$lib + GLIBC tag gets the glibc advice" || bad "$lib glibc advice" "rc=$rc err=$err"
done
clean_ldd
printf '%s: /lib/libfoo.so.1: version `FOO_2'"'"' not found (required by %s)\n' "$A/usr/bin/obsbot4linux" "$A/usr/bin/obsbot4linux" > "$T/ldd-bin"
run --
[ $rc -eq 127 ] && [[ $err == *"It needs a newer version"* ]] && [[ $err == *"pacman -F libfoo.so.1"* ]] &&
    [ "$(grep -c 'the package that provides it' <<< "$err")" -le 1 ] &&
    ok "an unknown library's too-old message gives lookup commands once" || bad "unknown too-old" "rc=$rc err=$err"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
