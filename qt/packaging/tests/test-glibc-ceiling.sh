#!/usr/bin/env bash
# Tests for qt/packaging/check-glibc-ceiling.sh (issue #15).
# Real ELF fixtures are compiled with the host C compiler; the non-numeric and
# unknown-tag cases use a stub readelf so they do not depend on the toolchain.
set -uo pipefail

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CHECK=${CHECK:-"$HERE/../check-glibc-ceiling.sh"}
CC=${CC:-cc}
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT

pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

# run <dir> <ceiling> [--print-max] -> sets rc, out (stdout), err (stderr)
run() {
    out=$("$CHECK" "$@" 2>"$T/err"); rc=$?
    err=$(cat "$T/err")
}

# --- fixtures ----------------------------------------------------------------
mkdir -p "$T/low" "$T/mixed/sub" "$T/relr" "$T/nonelf"
cat > "$T/puts.c" <<'EOF'
#include <stdio.h>
void hello(void) { puts("hi"); }
EOF
# GLIBC_ABI_DT_RELR only appears when there are relative relocations to pack.
cat > "$T/relr.c" <<'EOF'
static int a, b, c, d;
int *table[] = { &a, &b, &c, &d, &a, &b, &c, &d };
EOF
"$CC" -shared -fPIC -o "$T/low/liblow.so.1" "$T/puts.c" || { echo "cannot compile fixtures"; exit 2; }
cp "$T/low/liblow.so.1" "$T/mixed/liblow.so.1"
ln -s liblow.so.1 "$T/low/liblow.so"            # symlinks must not be scanned twice
echo 'not an ELF file' > "$T/nonelf/readme.txt"

# 1. A file within the ceiling passes; --print-max prints its requirement.
run "$T/low" 2.39 --print-max
low_max=$out
if [ $rc -eq 0 ] && [[ $out =~ ^2\.[0-9]+(\.[0-9]+)?$ ]] && [[ $err == *"1 ELF files"* ]]; then
    ok "within ceiling passes, prints max ($out), symlink not double-counted"
else bad "within ceiling passes" "rc=$rc out=$out err=$err"; fi

# 2. Over the ceiling fails and names the file and the version it needs.
run "$T/low" 2.0
if [ $rc -eq 1 ] && [[ $err == *"liblow.so.1: requires GLIBC_$low_max (ceiling is 2.0)"* ]]; then
    ok "over ceiling fails naming file + version"
else bad "over ceiling fails naming file + version" "rc=$rc err=$err"; fi

# 3. Exactly at the ceiling passes (ceiling is inclusive).
run "$T/low" "$low_max"
[ $rc -eq 0 ] && ok "requirement equal to ceiling passes" || bad "equal to ceiling passes" "rc=$rc err=$err"

# 4. Only the offending file is reported, with its path relative to the root.
"$CC" -shared -fPIC -o "$T/mixed/sub/libother.so" "$T/puts.c"
run "$T/mixed" 2.0
if [ $rc -eq 1 ] && [[ $err == *"liblow.so.1: requires"* ]] && [[ $err == *"sub/libother.so: requires"* ]]; then
    ok "every offending file is listed, relative path"
else bad "every offending file is listed" "rc=$rc err=$err"; fi

# 5. Non-ELF files are ignored.
cp "$T/nonelf/readme.txt" "$T/low/readme.txt"
run "$T/low" 2.39
[ $rc -eq 0 ] && [[ $err == *"OK: 1 ELF files"* ]] && ok "non-ELF files ignored" || bad "non-ELF files ignored" "rc=$rc out=$out err=$err"
rm -f "$T/low/readme.txt"
# ...but a tree with no ELF at all is an error: --print-max would print 0 and
# AppRun's glibc gate would never fire.
run "$T/nonelf" 2.39 --print-max
[ $rc -eq 2 ] && [ -z "$out" ] && [[ $err == *"no ELF files"* ]] && ok "no ELF files at all is an error, not 'OK, max 0'" ||
    bad "zero ELF files" "rc=$rc out=$out err=$err"
# An unreadable file is an error, not "not ELF" (its needs would go unchecked).
if [ "$(id -u)" -eq 0 ]; then echo "skip - unreadable file (running as root)"; else
mkdir -p "$T/locked"; cp "$T/low/liblow.so.1" "$T/locked/"; chmod 000 "$T/locked/liblow.so.1"
run "$T/locked" 2.39
[ $rc -eq 2 ] && [[ $err == *"cannot read liblow.so.1"* ]] && ok "an unreadable file is an error" || bad "unreadable file" "rc=$rc err=$err"
chmod 644 "$T/locked/liblow.so.1"
fi
# A symlink to the directory is followed.
ln -s low "$T/low-link"
run "$T/low-link" 2.39
[ $rc -eq 0 ] && [[ $err == *"OK: 1 ELF files"* ]] && ok "a symlinked directory is scanned" || bad "symlinked dir" "rc=$rc err=$err"

# 6. A real high requirement (free_sized is GLIBC_2.43) — only where the host
#    toolchain can produce one; the stub cases below cover the logic regardless.
cat > "$T/high.c" <<'EOF'
#include <stdlib.h>
void free_sized(void *, size_t);
void drop(void *p) { free_sized(p, 8); }
EOF
mkdir -p "$T/high"
if "$CC" -shared -fPIC -o "$T/high/libhigh.so" "$T/high.c" 2>/dev/null &&
   readelf -VW "$T/high/libhigh.so" | grep -q 'GLIBC_2.43'; then
    run "$T/high" 2.39
    if [ $rc -eq 1 ] && [[ $err == *"libhigh.so: requires GLIBC_2.43 (ceiling is 2.39)"* ]]; then
        ok "real GLIBC_2.43 file (the v0.3.1 failure) is rejected at 2.39"
    else bad "real GLIBC_2.43 file rejected" "rc=$rc err=$err"; fi
else
    echo "skip - real GLIBC_2.43 fixture (host glibc < 2.43); covered by stub case 8"
fi

# --- stub readelf for tags a compiler will not reliably emit ------------------
mkdir -p "$T/stub" "$T/tagdir"
printf '\177ELF' > "$T/tagdir/libtag.so"        # ELF magic is all is_elf checks
cat > "$T/stub/readelf" <<'EOF'
#!/bin/sh
cat <<OUT
Version symbols section '.gnu.version' contains 3 entries:
 Addr: 0x0  Offset: 0x0  Link: 3 (.dynsym)
  000:   0 (*local*)       2 (GLIBC_9.99)

Version needs section '.gnu.version_r' contains 1 entry:
 Addr: 0x0  Offset: 0x0  Link: 4 (.dynstr)
  000000: Version: 1  File: libc.so.6  Cnt: 2
  0x0010:   Name: GLIBC_2.2.5  Flags: none  Version: 3
  0x0020:   Name: $STUB_TAG  Flags: none  Version: 2
OUT
EOF
chmod +x "$T/stub/readelf"
stub_run() { STUB_TAG=$1 READELF="$T/stub/readelf" run "$T/tagdir" "$2" --print-max; }

# 7. GLIBC_ABI_DT_RELR maps to 2.36: passes at 2.39, fails at 2.35.
stub_run GLIBC_ABI_DT_RELR 2.39
[ $rc -eq 0 ] && [ "$out" = 2.36 ] && ok "GLIBC_ABI_DT_RELR counts as 2.36 (passes 2.39)" || bad "DT_RELR passes 2.39" "rc=$rc out=$out err=$err"
stub_run GLIBC_ABI_DT_RELR 2.35
[ $rc -eq 1 ] && [[ $err == *"libtag.so: requires GLIBC_ABI_DT_RELR (counts as GLIBC 2.36; ceiling is 2.35)"* ]] && ok "GLIBC_ABI_DT_RELR fails at 2.35" || bad "DT_RELR fails 2.35" "rc=$rc err=$err"

# 7b. Same version from a symbolic and a numeric tag: the report names the numeric one.
cat > "$T/stub/readelf2" <<'EOF2'
#!/bin/sh
printf "Version needs section '.gnu.version_r' contains 1 entry:\n  000000: Version: 1  File: libc.so.6  Cnt: 2\n  0x0010:   Name: GLIBC_ABI_DT_RELR  Flags: none  Version: 3\n  0x0020:   Name: GLIBC_2.36  Flags: none  Version: 2\n"
EOF2
chmod +x "$T/stub/readelf2"
READELF="$T/stub/readelf2" run "$T/tagdir" 2.35
[ $rc -eq 1 ] && [[ $err == *"libtag.so: requires GLIBC_2.36 (ceiling is 2.35)"* ]] &&
    ok "equal versions: report names the numeric tag" || bad "numeric tag preferred" "rc=$rc err=$err"
cat > "$T/stub/readelf3" <<'EOF3'
#!/bin/sh
printf "Version needs section '.gnu.version_r' contains 1 entry:\n  000000: Version: 1  File: libstdc++.so.6  Cnt: 2\n  0x0010:   Name: CXXABI_TM_1  Flags: none  Version: 3\n  0x0020:   Name: CXXABI_1.3  Flags: none  Version: 2\n"
EOF3
chmod +x "$T/stub/readelf3"
READELF="$T/stub/readelf3" run "$T/tagdir" 2.39 --ceiling CXXABI=1.2
[ $rc -eq 1 ] && [[ $err == *"libtag.so: requires CXXABI_1.3 (ceiling is 1.2)"* ]] &&
    ok "equal versions in a C++ family: report names the numeric tag" || bad "CXXABI tie" "rc=$rc err=$err"

# 8. A numeric tag above the ceiling fails; versions compare numerically (2.43 > 2.4).
stub_run GLIBC_2.43 2.39
[ $rc -eq 1 ] && [[ $err == *"libtag.so: requires GLIBC_2.43 (ceiling is 2.39)"* ]] && ok "GLIBC_2.43 fails at 2.39" || bad "GLIBC_2.43 fails" "rc=$rc err=$err"
stub_run GLIBC_2.4 2.39
[ $rc -eq 0 ] && [ "$out" = 2.4 ] && ok "GLIBC_2.4 is below 2.39 (numeric compare)" || bad "numeric compare" "rc=$rc out=$out err=$err"

# 9. Fail-closed: GLIBC_PRIVATE and unknown non-numeric tags are failures.
stub_run GLIBC_PRIVATE 2.39
[ $rc -eq 1 ] && [[ $err == *"unrecognised tag GLIBC_PRIVATE"* ]] && ok "GLIBC_PRIVATE fails closed" || bad "GLIBC_PRIVATE fails closed" "rc=$rc err=$err"
stub_run GLIBC_ABI_SOMETHING_NEW 2.39
[ $rc -eq 1 ] && [[ $err == *"GLIBC_ABI_SOMETHING_NEW"* ]] && ok "unknown tag fails closed" || bad "unknown tag fails closed" "rc=$rc err=$err"

# 10. Tags in the version DEFINITION or SYMBOLS sections are not requirements.
#     (The stub's symbols section mentions GLIBC_9.99; it must be ignored.)
stub_run GLIBC_2.30 2.39
[ $rc -eq 0 ] && [ "$out" = 2.30 ] && ok "only the version-needs section counts" || bad "version-needs only" "rc=$rc out=$out err=$err"

# 10b. C++ runtime ceilings (--ceiling FAMILY=VER), against the libstdc++ /
#      libgcc_s the user's system provides. A family without a ceiling is ignored.
stub_cxx() { STUB_TAG=$1 READELF="$T/stub/readelf" run "$T/tagdir" 2.39 --print-max "${@:2}"; }
CXX=(--ceiling GLIBCXX=3.4.33 --ceiling CXXABI=1.3.15 --ceiling GCC=14.0.0)
stub_cxx GLIBCXX_3.4.34 "${CXX[@]}"
[ $rc -eq 1 ] && [[ $err == *"libtag.so: requires GLIBCXX_3.4.34 (ceiling is 3.4.33)"* ]] &&
    ok "GLIBCXX above its ceiling fails naming file + version" || bad "GLIBCXX ceiling" "rc=$rc err=$err"
stub_cxx GLIBCXX_3.4.33 "${CXX[@]}"
[ $rc -eq 0 ] && [ "$out" = 2.2.5 ] && ok "GLIBCXX at ceiling passes; --print-max stays the GLIBC max" || bad "GLIBCXX at ceiling" "rc=$rc out=$out err=$err"
stub_cxx CXXABI_1.3.16 "${CXX[@]}"
[ $rc -eq 1 ] && [[ $err == *"requires CXXABI_1.3.16"* ]] && ok "CXXABI above its ceiling fails" || bad "CXXABI ceiling" "rc=$rc err=$err"
stub_cxx GCC_15.0.0 "${CXX[@]}"
[ $rc -eq 1 ] && [[ $err == *"requires GCC_15.0.0"* ]] && ok "GCC (libgcc_s) above its ceiling fails" || bad "GCC ceiling" "rc=$rc err=$err"
stub_cxx CXXABI_TM_1 "${CXX[@]}"
[ $rc -eq 0 ] && ok "CXXABI_TM_1 (on every x86_64 libstdc++) passes" || bad "CXXABI_TM_1 passes" "rc=$rc err=$err"
stub_cxx CXXABI_FLOAT128 "${CXX[@]}"
[ $rc -eq 0 ] && ok "CXXABI_FLOAT128 passes" || bad "CXXABI_FLOAT128 passes" "rc=$rc err=$err"
stub_cxx CXXABI_TM_1 --ceiling CXXABI=1.2
[ $rc -eq 1 ] && [[ $err == *"requires CXXABI_TM_1 (counts as CXXABI 1.3; ceiling is 1.2)"* ]] && ok "report names the real tag, not its mapped version" || bad "real tag in report" "rc=$rc err=$err"
stub_cxx CXXABI_SOMETHING_NEW "${CXX[@]}"
[ $rc -eq 1 ] && [[ $err == *"unrecognised tag CXXABI_SOMETHING_NEW"* ]] && ok "unknown non-numeric C++ tag fails closed" || bad "unknown C++ tag fails closed" "rc=$rc err=$err"
stub_cxx GLIBCXX_3.4.99
[ $rc -eq 0 ] && ok "family without a ceiling is not checked" || bad "unchecked family" "rc=$rc err=$err"
stub_cxx GLIBCXX_3.4.30 --ceiling FOO=1.0
[ $rc -eq 2 ] && ok "unknown --ceiling family is a usage error" || bad "unknown family" "rc=$rc"
# Real libstdc++ requirement from a compiled C++ fixture (any GLIBCXX tag).
mkdir -p "$T/cxx"
printf '#include <string>\nstd::string f(const char*s){return std::string(s)+"x";}\n' > "$T/cxx.cc"
if ! { command -v c++ >/dev/null && c++ -shared -fPIC -o "$T/cxx/libcxx.so" "$T/cxx.cc" 2>/dev/null &&
       readelf -VW "$T/cxx/libcxx.so" | grep -q 'Name: GLIBCXX_'; }; then
    echo "skip - real C++ fixture (no GCC libstdc++ toolchain); covered by stub cases"
else
    run "$T/cxx" 2.39 --ceiling GLIBCXX=3.3
    [ $rc -eq 1 ] && [[ $err == *"libcxx.so: requires GLIBCXX_3.4"* ]] &&
        ok "real C++ fixture checked against GLIBCXX ceiling" || bad "real C++ fixture" "rc=$rc err=$err"
fi

# 11. A readelf failure on an ELF file is an error, not a silent pass.
printf '#!/bin/sh\nexit 1\n' > "$T/stub/readelf"
READELF="$T/stub/readelf" run "$T/tagdir" 2.39
[ $rc -eq 2 ] && ok "readelf failure is an error (exit 2)" || bad "readelf failure is an error" "rc=$rc err=$err"

# 11b. No version-needs section and readelf -d fails: error, not "no requirement".
printf '#!/bin/sh\ncase "$1" in -V) echo "No version information found in this file."; exit 0 ;; *) exit 1 ;; esac\n' > "$T/stub/readelf-dfail"
chmod +x "$T/stub/readelf-dfail"
READELF="$T/stub/readelf-dfail" run "$T/tagdir" 2.39
[ $rc -eq 2 ] && [[ $err == *"-d failed"* ]] && ok "readelf -d failure on the fallback path is an error" || bad "readelf -d failure" "rc=$rc err=$err"

# 12. Stripped section headers.
# A binary stripped of its section headers still makes the loader enforce its
# version needs (DT_VERNEED via program headers); the checker must not read
# that as "no requirement". Same bytes before and after stripping.
mkdir -p "$T/nosh-before" "$T/nosh-after" "$T/nosh-unversioned"
echo 'int main(void){return 0;}' > "$T/m.c"
"$CC" -o "$T/nosh-before/prog" "$T/puts.c" "$T/m.c" || { echo "cannot compile fixtures"; exit 2; }
cp "$T/nosh-before/prog" "$T/nosh-after/prog"
if strip --strip-section-headers "$T/nosh-after/prog" 2>/dev/null; then
    run "$T/nosh-before" 2.39
    [ $rc -eq 0 ] && ok "sectioned binary within the ceiling passes" || bad "sectioned binary" "rc=$rc err=$err"
    run "$T/nosh-after" 2.39
    [ $rc -eq 1 ] && [[ $err == *"prog: declares version requirements the checker cannot read"* ]] &&
        ok "the same binary without section headers fails closed, naming it" || bad "no-section-headers bypass" "rc=$rc err=$err"
    "$CC" -nostdlib -shared -fPIC -o "$T/nosh-unversioned/libplain.so" "$T/relr.c" || { echo "cannot compile fixtures"; exit 2; }
    strip --strip-section-headers "$T/nosh-unversioned/libplain.so" || { echo "cannot strip fixture"; exit 2; }
    if [ "$(readelf -h "$T/nosh-unversioned/libplain.so" | awk '/Number of section headers/ {print $NF}')" != 0 ]; then
        bad "fixture still has section headers (test would prove nothing)"
    fi
    run "$T/nosh-unversioned" 2.39
    [ $rc -eq 0 ] && [[ $err == *"OK: 1 ELF files"* ]] &&
        ok "a truly unversioned ELF without section headers still passes" || bad "unversioned no-sh" "rc=$rc err=$err"
else echo "skip - strip --strip-section-headers unsupported by this binutils"; fi

# 13. Usage errors.
run "$T/does-not-exist" 2.39; [ $rc -eq 2 ] && ok "missing dir is a usage error" || bad "missing dir" "rc=$rc"
run "$T/low" two;             [ $rc -eq 2 ] && ok "bad ceiling is a usage error" || bad "bad ceiling" "rc=$rc"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
