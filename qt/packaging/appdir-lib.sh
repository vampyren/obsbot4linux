# AppDir helpers for build-appimage.sh (issue #15). Sourced, not executed;
# tests/test-appdir-lib.sh drives each function against a fake AppDir.
# Functions report problems on stderr and return non-zero; the caller decides.

# Libraries the user's system provides (issue #15). Copies taken from the build
# machine pin the AppImage to that machine's glibc (v0.3.1: GLib needed
# GLIBC_2.43; a later host update did the same to libmp3lame, pulled in by the
# PulseAudio client). Both keep a stable ABI and are on every desktop, and the
# PulseAudio client should match the user's own sound server anyway — the same
# reasoning as the GPU stack.
#   GLib family:       needed by Qt Core/Gui (event loop) and the network plugin.
#   PulseAudio client: libpulse is linked by Qt Multimedia; libpulsecommon is its
#                      private, version-locked half and must go with it.
HOST_PROVIDED_LIBS=(
    'libglib-2.0.so*' 'libgio-2.0.so*' 'libgobject-2.0.so*' 'libgmodule-2.0.so*' 'libgthread-2.0.so*'
    'libpulse.so*' 'libpulse-simple.so*' 'libpulsecommon-*.so'
)
# What only those libraries pulled in. Removed only once nothing still bundled
# needs them. Globs, so a different soname version on the build host still matches.
ORPHAN_CANDIDATES=(
    'libffi.so*' 'libmount.so*' 'libblkid.so*' 'libselinux.so*' 'libpcre2-8.so*'
    'libsndfile.so*' 'libFLAC.so*' 'libvorbis.so*' 'libvorbisenc.so*' 'libogg.so*' 'libopus.so*'
    'libmpg123.so*' 'libmp3lame.so*' 'libasyncns.so*' 'libapparmor.so*'
)

# is_elf FILE: true when FILE starts with the ELF magic (judged by content, not name).
# Pure bash (no subprocesses): it runs on every file of a ~1,700-file AppDir.
is_elf() { local m=''; LC_ALL=C IFS= read -r -d '' -n 4 m 2>/dev/null < "$1"; [ "$m" = $'\x7fELF' ]; }

# elf_soname FILE: the file's DT_SONAME, or its file name when it has none.
elf_soname() {
    local s
    s=$(readelf -dW "$1" 2>/dev/null | sed -n 's/.*(SONAME).*\[\(.*\)\].*/\1/p')
    printf '%s\n' "${s:-${1##*/}}"
}

# sdk_soname BINARY: the libdev soname the binary links (exactly one).
sdk_soname() {
    local n
    n=$(readelf -dW "$1" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(libdev\.so[^]]*\)\].*/\1/p')
    if [ -z "$n" ] || [ "$(printf '%s\n' "$n" | wc -l)" -ne 1 ]; then
        echo "error: $1 must link exactly one libdev.so* (found: ${n:-none})" >&2
        return 1
    fi
    printf '%s\n' "$n"
}

# verify_approved_sdk SDK_LIB_DIR SONAME SHA256: the approved SDK library is
# present in SDK_LIB_DIR with exactly these bytes. Says which check failed.
verify_approved_sdk() {
    local f="$1/$2" got
    if [ ! -f "$f" ]; then
        echo "error: approved OBSBOT SDK $2 not found in $1" >&2
        return 1
    fi
    got=$(sha256sum < "$f" | cut -d' ' -f1)
    if [ "$got" != "$3" ]; then
        echo "error: $f is not the approved OBSBOT SDK build" >&2
        echo "       expected sha256 $3" >&2
        echo "       found    sha256 $got" >&2
        return 1
    fi
}

# bundle_sdk APPDIR SDK_LIB_DIR: copy exactly the SDK library the binary links —
# never a hard-coded file name: an SDK drop can ship several libdev builds.
bundle_sdk() {
    local soname
    soname=$(sdk_soname "$1/usr/bin/obsbot4linux") || return 1
    if [ ! -f "$2/$soname" ]; then
        echo "error: the binary links $soname, which is not in $2" >&2
        return 1
    fi
    # Explicit checks: callers run this inside $(...), where `set -e` does not apply.
    if ! mkdir -p "$1/usr/lib" || ! cp -L "$2/$soname" "$1/usr/lib/$soname" ||
       ! cmp -s "$2/$soname" "$1/usr/lib/$soname"; then
        echo "error: could not copy $soname into $1/usr/lib" >&2
        return 1
    fi
    printf '%s\n' "$soname"
}

# assert_single_sdk APPDIR SONAME: the only libdev.so* in usr/lib is SONAME.
# Searches the WHOLE AppDir (files and symlinks): a second SDK in a plugin
# folder would be just as loadable.
assert_single_sdk() {
    local files
    files=$(find "$1/" \( -type f -o -type l \) -name 'libdev.so*' -printf '%P\n' | sort)
    if [ "$files" != "usr/lib/$2" ]; then
        echo "error: bundled SDK files [$(printf '%s ' $files)] != the linked soname at [usr/lib/$2]" >&2
        return 1
    fi
}

# host_provided_files APPDIR: every file or symlink anywhere in the AppDir whose
# name matches HOST_PROVIDED_LIBS, NUL-separated.
host_provided_files() {
    local pat args=()
    for pat in "${HOST_PROVIDED_LIBS[@]}"; do args+=(-o -name "$pat"); done
    find "$1/" \( -type f -o -type l \) \( "${args[@]:1}" \) -print0
}

# remove_host_provided APPDIR: delete the HOST_PROVIDED_LIBS copies, wherever
# they are in the AppDir, then verify none is left.
remove_host_provided() {
    local f left
    while IFS= read -r -d '' f; do
        rm -f -- "$f" && echo "   removed ${f#"$1"/}"
    done < <(host_provided_files "$1")
    left=$(host_provided_files "$1" | tr '\0' ' ')
    if [ -n "$left" ]; then echo "error: host-provided libraries still bundled: $left" >&2; return 1; fi
}

# elf_needed FILE: the file's DT_NEEDED sonames, one per line. Fails (with
# readelf's message on stderr) when readelf cannot read the file: callers must
# not mistake an unreadable file for one that needs nothing.
elf_needed() {
    local out
    out=$(LC_ALL=C readelf -dW "$1" 2>&1) || { echo "error: readelf cannot read $1: ${out%%$'\n'*}" >&2; return 1; }
    sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' <<< "$out"
}

# elf_files DIR OUT: NUL-separated list of every regular file with the ELF magic
# under DIR (DIR may be a symlink). Fails if find fails.
elf_files() {
    local f
    : > "$2" || return 1
    find "$1/" -type f -print0 > "$2.all" || { echo "error: cannot list $1" >&2; rm -f -- "$2.all"; return 1; }
    while IFS= read -r -d '' f; do is_elf "$f" && printf '%s\0' "$f" >> "$2"; done < "$2.all"
    rm -f -- "$2.all"
}

# prune_orphans APPDIR: remove each ORPHAN_CANDIDATES library that nothing else
# bundled reaches. Roots are every bundled ELF (any regular file in the AppDir
# with the ELF magic, wherever it lives) that is not a candidate; a
# candidate stays only if a root needs it, directly or through other kept
# candidates (chains: libpulsecommon -> libsndfile -> libFLAC -> libogg ...).
# Candidates that only need each other are unreachable, so they go too.
# Matching is by each file's real SONAME; every file (and symlink) carrying an
# unkept SONAME is removed. Reports what it keeps.
prune_orphans() {
    local pat f soname dep changed=1 nl='
'
    local -A files=()     # soname -> newline-separated candidate paths
    local -A is_cand=()   # path -> 1
    for pat in "${ORPHAN_CANDIDATES[@]}"; do
        for f in "$1"/usr/lib/$pat; do
            if [ -e "$f" ] || [ -L "$f" ]; then
                soname=$(elf_soname "$f")
                files[$soname]="${files[$soname]:-}$f$nl"
                is_cand[$f]=1
            fi
        done
    done
    [ ${#files[@]} -gt 0 ] || return 0
    local -A keep=()
    local list deps roots=0
    list=$(mktemp) || return 1
    elf_files "$1" "$list" || { rm -f -- "$list"; return 1; }
    while IFS= read -r -d '' f; do
        [ -n "${is_cand[$f]:-}" ] && continue
        roots=$((roots + 1))
        deps=$(elf_needed "$f") || { rm -f -- "$list"; return 1; }
        while IFS= read -r soname; do
            if [ -n "$soname" ] && [ -n "${files[$soname]:-}" ]; then keep[$soname]=1; fi
        done <<< "$deps"
    done < "$list"
    rm -f -- "$list"
    # No root at all means the scan saw nothing (wrong path?): deleting every
    # candidate on that basis would be wrong.
    [ $roots -gt 0 ] || { echo "error: prune_orphans found no ELF files in $1" >&2; return 1; }
    while [ $changed -eq 1 ]; do          # close over what kept candidates need
        changed=0
        for soname in "${!keep[@]}"; do
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                deps=$(elf_needed "$f") || return 1
                while IFS= read -r dep; do
                    if [ -n "$dep" ] && [ -n "${files[$dep]:-}" ] && [ -z "${keep[$dep]:-}" ]; then
                        keep[$dep]=1; changed=1
                    fi
                done <<< "$deps"
            done <<< "${files[$soname]}"
        done
    done
    for soname in $(printf '%s\n' "${!files[@]}" | sort); do
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            if [ -n "${keep[$soname]:-}" ]; then
                echo "   keeping ${f##*/} (needed by a bundled library)"
            else
                rm -f "$f"; echo "   removed orphan ${f##*/}"
            fi
        done <<< "${files[$soname]}"
    done
}

# --- symbols the payload takes from host-provided libraries ----------------------
# GLib does not version its symbols, so the glibc-style version check cannot see
# that bundled Qt needs a GLib function newer than the oldest supported host has:
# that would only show up as "undefined symbol" at run time. So: before removing
# the build machine's copies, record what they export (record_host_exports);
# afterwards every symbol a bundled ELF imports from them must also exist in the
# reference floor (host-abi/*.symbols, made by host-abi/make-reference.sh).

# record_host_exports APPDIR OUT: "soname symbol" lines for every symbol the
# bundled HOST_PROVIDED_LIBS copies define. Run before remove_host_provided.
record_host_exports() {
    local f so
    : > "$2" || return 1
    while IFS= read -r -d '' f; do
        [ -f "$f" ] || continue
        so=$(elf_soname "$f")
        nm -D --defined-only "$f" | awk -v so="$so" 'NF >= 3 { s = $NF; sub(/@.*/, "", s); print so, s }' >> "$2" ||
            { echo "error: cannot read the symbols of $f" >&2; return 1; }
    done < <(host_provided_files "$1")
    sort -u -o "$2" "$2"    # a soname symlink and its file would list everything twice
}


# check_host_symbols APPDIR EXPORTS REFERENCE: fail closed unless
#  - every host-provided soname a bundled ELF needs is in REFERENCE, with
#    recorded exports, and
#  - every strong undefined symbol of a bundled ELF that a recorded host library
#    exports is exported by that same soname in REFERENCE. A bundled library
#    defining the same name does NOT excuse it: whether that definition wins
#    depends on load order and dlopen scope, which this check cannot see.
# Any nm failure, or a payload that needs host libraries but imports nothing
# from them, is an error rather than a vacuous pass. Lists each offending file
# and symbol; prints a one-line summary on success.
check_host_symbols() {
    local d f rel so n=0 elves=0 pat label
    [ -s "$2" ] || { echo "error: no host-library exports recorded in $2" >&2; return 1; }
    if ! awk '$1 !~ /^#/ && NF >= 2 { f = 1; exit } END { exit !f }' "$3" 2>/dev/null; then
        echo "error: reference symbol list $3 is missing or has no symbols" >&2; return 1
    fi
    [ -d "$1/usr" ] || { echo "error: $1/usr not found" >&2; return 1; }
    label=$(sed -n 's/^# reference: //p' "$3" | head -n 1)
    label=${label:-the reference}
    d=$(mktemp -d) || return 1
    : > "$d/undef"; : > "$d/needed"; : > "$d/needed-host"
    elf_files "$1" "$d/files" || { rm -rf -- "$d"; return 1; }
    while IFS= read -r -d '' f; do
        elves=$((elves + 1))
        rel=${f#"$1"/}
        if ! nm -D --undefined-only "$f" > "$d/nm" 2>"$d/nm.err"; then
            echo "error: nm cannot read $rel: $(head -n 1 "$d/nm.err")" >&2; n=1; continue
        fi
        awk -v r="$rel" '$1 == "U" { s = $2; sub(/@.*/, "", s); print r, s }' "$d/nm" >> "$d/undef"
        if ! elf_needed "$f" > "$d/deps"; then n=1; continue; fi
        awk -v r="$rel" 'NF { print r, $1 }' "$d/deps" >> "$d/needed"
    done < "$d/files"
    if [ $elves -eq 0 ]; then
        echo "error: no ELF files under $1 — nothing to check" >&2; rm -rf -- "$d"; return 1
    fi
    # Needed host-provided sonames: must be recorded and present in the floor.
    while read -r rel so; do
        for pat in "${HOST_PROVIDED_LIBS[@]}"; do
            # shellcheck disable=SC2254
            case $so in $pat)
                echo "$so" >> "$d/needed-host"
                if ! awk -v so="$so" '$1 == so { found = 1; exit } END { exit !found }' "$2"; then
                    echo "error: $rel needs host library $so, whose symbols were not recorded" >&2; n=1
                fi
                # Exact name: the loader opens DT_NEEDED by file name.
                if ! awk -v so="$so" '$1 == so { found = 1; exit } END { exit !found }' "$3"; then
                    echo "error: $rel needs host library $so, which $label does not have" >&2; n=1
                fi ;;
            esac
        done
    done < "$d/needed"
    # Each import a recorded host library exports must be exported by one of
    # those same libraries (by soname key) in the floor.
    if ! awk -v label="$label" -v musthave="$([ -s "$d/needed-host" ] && echo 1 || echo 0)" -v out="$d/count" '
        # Symbols are matched by soname key: libpulsecommon carries PulseAudio`s
        # version in its soname (16.1 on the floor, 17.0 on a newer build host).
        # Only for symbols: DT_NEEDED is matched exactly above, as the loader does.
        function key(s) { if (s ~ /^libpulsecommon-.*\.so$/) return "libpulsecommon"; return s }
        FILENAME == ARGV[1] { if (index(" " hx[$2] " ", " " $1 " ") == 0) hx[$2] = hx[$2] " " $1; next }
        FILENAME == ARGV[2] { if ($1 !~ /^#/ && NF >= 2) floor[key($1), $2] = 1; next }
        ($2 in hx) {
            used[$2] = 1
            m = split(hx[$2], sos, " "); okay = 0
            for (i = 1; i <= m; i++) if ((key(sos[i]), $2) in floor) okay = 1
            if (!okay && !(($1, $2) in told)) {
                told[$1, $2] = 1
                printf "%s: needs %s from%s, which %s does not provide\n", $1, $2, hx[$2], label > "/dev/stderr"
                bad = 1
            }
        }
        END {
            for (s in used) c++
            print c + 0 > out
            if (bad) exit 1
            if (c == 0 && musthave) {
                print "error: the payload needs host GLib/PulseAudio but no imports from them were found" > "/dev/stderr"
                exit 1
            }
        }' "$2" "$3" "$d/undef"; then n=1; fi
    if [ $n -eq 0 ]; then
        echo "host library symbol check OK: $(cat "$d/count") symbols from host GLib/PulseAudio in $elves ELF files, all in $label"
    fi
    rm -rf -- "$d"
    return $n
}

# check_no_apprun_hooks APPDIR: our AppRun replaces linuxdeploy's. That is only
# safe while linuxdeploy made a plain symlink and no hooks; refuse otherwise so a
# tool update cannot silently drop its environment setup.
check_no_apprun_hooks() {
    if [ -e "$1/AppRun.wrapped" ] || [ -d "$1/apprun-hooks" ]; then
        echo "error: linuxdeploy created AppRun hooks (AppRun.wrapped / apprun-hooks/);" \
             "fold them into qt/packaging/AppRun before replacing it" >&2
        return 1
    fi
    if [ -e "$1/AppRun" ] && [ ! -L "$1/AppRun" ]; then
        echo "error: linuxdeploy's AppRun is not the expected symlink to the binary" >&2
        return 1
    fi
}

# install_apprun APPDIR TEMPLATE GLIBC_REQUIRED: install our AppRun with the
# payload's glibc requirement embedded.
install_apprun() {
    rm -f "$1/AppRun"
    sed "s/@GLIBC_REQUIRED@/$3/" "$2" > "$1/AppRun"
    chmod 755 "$1/AppRun"
    if ! grep -q "^GLIBC_REQUIRED='$3'\$" "$1/AppRun"; then
        echo "error: AppRun glibc requirement was not embedded" >&2
        return 1
    fi
}
