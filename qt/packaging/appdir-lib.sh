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

# bundle_sdk APPDIR SDK_LIB_DIR: copy exactly the SDK library the binary links —
# never a hard-coded file name: an SDK drop can ship several libdev builds.
bundle_sdk() {
    local soname
    soname=$(sdk_soname "$1/usr/bin/obsbot4linux") || return 1
    if [ ! -f "$2/$soname" ]; then
        echo "error: the binary links $soname, which is not in $2" >&2
        return 1
    fi
    mkdir -p "$1/usr/lib"
    cp -L "$2/$soname" "$1/usr/lib/$soname"
    printf '%s\n' "$soname"
}

# assert_single_sdk APPDIR SONAME: the only libdev.so* in usr/lib is SONAME.
assert_single_sdk() {
    local files
    files=$(find "$1/usr/lib" -maxdepth 1 -name 'libdev.so*' -printf '%f\n' | sort)
    if [ "$files" != "$2" ]; then
        echo "error: bundled SDK files [$(printf '%s ' $files)] != linked soname [$2]" >&2
        return 1
    fi
}

# remove_host_provided APPDIR: delete the HOST_PROVIDED_LIBS copies.
remove_host_provided() {
    local pat f
    for pat in "${HOST_PROVIDED_LIBS[@]}"; do
        for f in "$1"/usr/lib/$pat; do
            if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "   removed ${f##*/}"; fi
        done
    done
}

# needed_sonames APPDIR: every DT_NEEDED soname of every bundled ELF, one per line.
needed_sonames() {
    local deps   # captured first: `grep -q` in a pipe would trip pipefail via SIGPIPE
    deps=$(find "$1/usr" -type f \( -name '*.so*' -o -path "$1/usr/bin/*" \) -print0 |
           xargs -0 -r readelf -dW 2>/dev/null || true)
    printf '%s\n' "$deps" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' | sort -u
}

# prune_orphans APPDIR: remove ORPHAN_CANDIDATES that no bundled ELF needs,
# repeating until nothing changes (chains: libpulsecommon -> libsndfile ->
# libFLAC -> libogg ...). Reports what it keeps.
prune_orphans() {
    local changed=1 pat f needed
    while [ $changed -eq 1 ]; do
        changed=0
        needed=$(needed_sonames "$1")
        for pat in "${ORPHAN_CANDIDATES[@]}"; do
            for f in "$1"/usr/lib/$pat; do
                [ -f "$f" ] || continue
                if ! grep -Fxq -- "$(elf_soname "$f")" <<< "$needed"; then
                    rm -f "$f"; echo "   removed orphan ${f##*/}"; changed=1
                fi
            done
        done
    done
    for pat in "${ORPHAN_CANDIDATES[@]}"; do
        for f in "$1"/usr/lib/$pat; do
            if [ -f "$f" ]; then echo "   keeping ${f##*/} (still needed by another bundled library)"; fi
        done
    done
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
