#!/usr/bin/env bash
# Fail if any ELF file under <dir> requires a newer glibc than <ceiling> — and,
# optionally, a newer C++ runtime (libstdc++ / libgcc_s) than given ceilings.
#
# Usage:
#   check-glibc-ceiling.sh <dir> <ceiling> [--print-max] [--ceiling FAMILY=VER]...
#     FAMILY is GLIBCXX, CXXABI or GCC (libgcc_s), e.g. --ceiling GLIBCXX=3.4.33
#
# Reads each ELF file's "version needs" table (.gnu.version_r) — the exact list
# the dynamic loader checks against the host's libraries at startup — and takes
# the highest version it names per family. Any file above a ceiling fails the
# check, and the report names every such file with the version it requires.
# Families without a ceiling are not checked.
#
# Fail-closed: a tag in a checked family that is not a plain version number and
# is not in the small known table below (e.g. GLIBC_PRIVATE, or a tag newer than
# this script) is a failure, not a skip — we cannot prove the ceiling covers it.
#
# Output: a per-requirement summary on stderr. With --print-max, stdout gets only
# the highest GLIBC version required across all files (e.g. "2.39"), for embedding.
# Exit: 0 = everything within the ceiling, 1 = over the ceiling / unknown tag,
#       2 = usage or tooling error.
set -euo pipefail

READELF=${READELF:-readelf}   # overridable so tests can feed synthetic tables

usage() { echo "usage: $0 <dir> <ceiling> [--print-max] [--ceiling FAMILY=VER]..." >&2; exit 2; }
[ $# -ge 2 ] || usage
DIR=$1
CEILING=$2
shift 2
PRINT_MAX=0
declare -A CEIL=([GLIBC]=$CEILING)
while [ $# -gt 0 ]; do
    case $1 in
        --print-max) PRINT_MAX=1 ;;
        --ceiling)
            [ $# -ge 2 ] || usage
            fam=${2%%=*}; ver=${2#*=}
            case $fam in GLIBCXX|CXXABI|GCC) ;; *) echo "error: unknown family '$fam'" >&2; exit 2 ;; esac
            [[ $ver =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "error: bad ceiling '$2'" >&2; exit 2; }
            CEIL[$fam]=$ver; shift ;;
        *) usage ;;
    esac
    shift
done
[ -d "$DIR" ] || { echo "error: not a directory: $DIR" >&2; exit 2; }
[[ $CEILING =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "error: bad ceiling '$CEILING'" >&2; exit 2; }
command -v "$READELF" >/dev/null || { echo "error: $READELF not found (install binutils)" >&2; exit 2; }

# Non-numeric tags with a known equivalent. Anything else non-numeric fails.
known_tag_version() {
    case $1 in
        GLIBC_ABI_DT_RELR) echo 2.36 ;;   # DT_RELR packed relocations, glibc 2.36+
        # Defined by x86_64 libstdc++ for many releases, including the reference
        # runtime (verified in Ubuntu 24.04's libstdc++.so.6.0.33): count them
        # as the CXXABI baseline, which every ceiling covers.
        CXXABI_TM_1|CXXABI_FLOAT128) echo 1.3 ;;
        *) return 1 ;;
    esac
}

# version_gt A B: true when A is strictly newer than B.
version_gt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]; }

is_elf() { [ "$(head -c 4 -- "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }

# Family of a version tag (longest prefix first: GLIBCXX_ before GLIBC_).
tag_family() {
    case $1 in
        GLIBCXX_*) echo GLIBCXX ;; CXXABI_*) echo CXXABI ;;
        GLIBC_*)   echo GLIBC ;;   GCC_*)    echo GCC ;;
        *) return 1 ;;
    esac
}

# Print the GLIBC/GLIBCXX/CXXABI/GCC tags in the version-needs section, one per line.
# Exit 3 when the dynamic table declares version needs (DT_VERNEED, read via the
# program headers) but readelf -V shows no version-needs section: e.g. a binary
# stripped of its section headers still makes the loader enforce GLIBC_2.43.
glibc_tags() {
    local out dyn
    out=$(LC_ALL=C "$READELF" -V -W -- "$1" 2>&1) || { echo "error: $READELF failed on $1" >&2; return 2; }
    # Here-strings, not pipes: grep -q exiting early must not SIGPIPE printf
    # into a false "no section" under pipefail.
    if ! grep -q '^Version needs section' <<< "$out"; then
        dyn=$(LC_ALL=C "$READELF" -d -W -- "$1" 2>&1) || { echo "error: $READELF -d failed on $1: ${dyn%%$'\n'*}" >&2; return 2; }
        if grep -q '(VERNEED)' <<< "$dyn"; then return 3; fi
    fi
    printf '%s\n' "$out" | awk '
        /^Version needs section/      { inneed = 1; next }
        /^Version (definition|symbols) section/ { inneed = 0; next }
        inneed && match($0, /Name: (GLIBC|GLIBCXX|CXXABI|GCC)_[^ ]+/) {
            print substr($0, RSTART + 6, RLENGTH - 6)
        }'
}

ceilings_desc() { local k o=''; for k in GLIBC GLIBCXX CXXABI GCC; do [ -n "${CEIL[$k]:-}" ] && o="$o${o:+, }$k ${CEIL[$k]}"; done; printf '%s' "$o"; }

overall_max=""       # highest GLIBC requirement (for --print-max / the report)
overall_file=""
failures=()
nfiles=0

# File list first (DIR/ so a symlinked DIR is followed), so a find failure is seen.
LIST=$(mktemp) || exit 2
if ! find "$DIR/" -type f -print0 > "$LIST.u" || ! sort -z "$LIST.u" > "$LIST"; then
    echo "error: cannot list $DIR" >&2; rm -f -- "$LIST" "$LIST.u"; exit 2
fi
rm -f -- "$LIST.u"
while IFS= read -r -d '' f; do
    # Unreadable is not "not ELF": skipping it would leave its needs unchecked.
    [ -r "$f" ] || { echo "error: cannot read ${f#"$DIR"/}" >&2; rm -f -- "$LIST"; exit 2; }
    is_elf "$f" || continue
    nfiles=$((nfiles + 1))
    rel=${f#"$DIR"/}
    rc=0; tags=$(glibc_tags "$f") || rc=$?
    if [ $rc -eq 3 ]; then
        failures+=("$rel: declares version requirements the checker cannot read (no section headers?) — cannot prove the ceilings")
        continue
    elif [ $rc -ne 0 ]; then exit 2; fi
    declare -A fmax=() ftag=()
    while IFS= read -r tag; do
        [ -n "$tag" ] || continue
        fam=$(tag_family "$tag") || continue
        [ -n "${CEIL[$fam]:-}" ] || continue          # family not checked
        ver=${tag#"$fam"_}
        if ! [[ $ver =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
            if ! ver=$(known_tag_version "$tag"); then
                failures+=("$rel: requires unrecognised tag $tag (cannot prove the $fam ${CEIL[$fam]} ceiling covers it)")
                continue
            fi
        fi
        if [ -z "${fmax[$fam]:-}" ] || version_gt "$ver" "${fmax[$fam]}"; then
            fmax[$fam]=$ver; ftag[$fam]=$tag
        elif [ "$ver" = "${fmax[$fam]}" ] && [ "$tag" = "${fam}_$ver" ]; then
            ftag[$fam]=$tag    # same version: name the plain numeric tag
        fi
    done <<< "$tags"
    for fam in "${!fmax[@]}"; do
        if version_gt "${fmax[$fam]}" "${CEIL[$fam]}"; then
            if [ "${ftag[$fam]}" = "${fam}_${fmax[$fam]}" ]; then
                failures+=("$rel: requires ${ftag[$fam]} (ceiling is ${CEIL[$fam]})")
            else
                failures+=("$rel: requires ${ftag[$fam]} (counts as $fam ${fmax[$fam]}; ceiling is ${CEIL[$fam]})")
            fi
        fi
    done
    if [ -n "${fmax[GLIBC]:-}" ] && { [ -z "$overall_max" ] || version_gt "${fmax[GLIBC]}" "$overall_max"; }; then
        overall_max=${fmax[GLIBC]}
        overall_file=$rel
    fi
    unset fmax ftag
done < "$LIST"
rm -f -- "$LIST"

# Nothing scanned is not a pass: the build embeds --print-max in AppRun's gate.
if [ $nfiles -eq 0 ]; then
    echo "error: no ELF files under $DIR — nothing to check" >&2
    exit 2
fi

if [ ${#failures[@]} -gt 0 ]; then
    echo "glibc ceiling check FAILED (ceilings: $(ceilings_desc)) — these bundled files need newer runtime libraries:" >&2
    printf '  %s\n' "${failures[@]}" >&2
    exit 1
fi

if [ -n "$overall_max" ]; then
    echo "glibc ceiling check OK: $nfiles ELF files, highest requirement GLIBC_$overall_max ($overall_file); ceilings: $(ceilings_desc)" >&2
else
    echo "glibc ceiling check OK: $nfiles ELF files, no versioned glibc requirement; ceilings: $(ceilings_desc)" >&2
fi
[ $PRINT_MAX -eq 1 ] && echo "${overall_max:-0}"
exit 0
