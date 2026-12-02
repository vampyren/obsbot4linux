#!/usr/bin/env bash
# Fail if any ELF file under <dir> requires a newer glibc than <ceiling>.
#
# Usage:
#   check-glibc-ceiling.sh <dir> <ceiling> [--print-max]
#
# Reads each ELF file's "version needs" table (.gnu.version_r) — the exact list
# the dynamic loader checks against the host's libc at startup — and takes the
# highest GLIBC_x.y it names. Any file above <ceiling> fails the check, and the
# report names every such file with the version it requires.
#
# Fail-closed: a GLIBC_* tag that is not a plain version number and is not in the
# small known table below (e.g. GLIBC_PRIVATE, or a tag newer than this script)
# is a failure, not a skip — we cannot prove it is satisfied by <ceiling>.
#
# Output: a per-requirement summary on stderr. With --print-max, stdout gets only
# the highest version required across all files (e.g. "2.39"), for embedding.
# Exit: 0 = everything within the ceiling, 1 = over the ceiling / unknown tag,
#       2 = usage or tooling error.
set -euo pipefail

READELF=${READELF:-readelf}   # overridable so tests can feed synthetic tables

usage() { echo "usage: $0 <dir> <ceiling> [--print-max]" >&2; exit 2; }
[ $# -ge 2 ] || usage
DIR=$1
CEILING=$2
PRINT_MAX=0
[ "${3:-}" = "--print-max" ] && PRINT_MAX=1
[ -d "$DIR" ] || { echo "error: not a directory: $DIR" >&2; exit 2; }
[[ $CEILING =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "error: bad ceiling '$CEILING'" >&2; exit 2; }
command -v "$READELF" >/dev/null || { echo "error: $READELF not found (install binutils)" >&2; exit 2; }

# Non-numeric GLIBC_* tags whose minimum glibc release is known.
known_tag_version() {
    case $1 in
        GLIBC_ABI_DT_RELR) echo 2.36 ;;   # DT_RELR packed relocations, glibc 2.36+
        *) return 1 ;;
    esac
}

# version_gt A B: true when A is strictly newer than B.
version_gt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]; }

is_elf() { [ "$(head -c 4 -- "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }

# Print the GLIBC_* tags in the file's version-needs section, one per line.
glibc_tags() {
    local out
    out=$(LC_ALL=C "$READELF" -V -W -- "$1" 2>&1) || { echo "error: $READELF failed on $1" >&2; return 2; }
    printf '%s\n' "$out" | awk '
        /^Version needs section/      { inneed = 1; next }
        /^Version (definition|symbols) section/ { inneed = 0; next }
        inneed && match($0, /Name: GLIBC_[^ ]+/) {
            print substr($0, RSTART + 6, RLENGTH - 6)
        }'
}

overall_max=""
overall_file=""
failures=()
nfiles=0

while IFS= read -r -d '' f; do
    is_elf "$f" || continue
    nfiles=$((nfiles + 1))
    rel=${f#"$DIR"/}
    tags=$(glibc_tags "$f") || exit 2
    file_max=""
    while IFS= read -r tag; do
        [ -n "$tag" ] || continue
        ver=${tag#GLIBC_}
        if ! [[ $ver =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
            if ! ver=$(known_tag_version "$tag"); then
                failures+=("$rel: requires unrecognised glibc tag $tag (cannot prove it is satisfied by $CEILING)")
                continue
            fi
        fi
        if [ -z "$file_max" ] || version_gt "$ver" "$file_max"; then file_max=$ver; fi
    done <<< "$tags"
    [ -n "$file_max" ] || continue
    if version_gt "$file_max" "$CEILING"; then
        failures+=("$rel: requires GLIBC_$file_max (ceiling is $CEILING)")
    fi
    if [ -z "$overall_max" ] || version_gt "$file_max" "$overall_max"; then
        overall_max=$file_max
        overall_file=$rel
    fi
done < <(find "$DIR" -type f -print0 | sort -z)

if [ ${#failures[@]} -gt 0 ]; then
    echo "glibc ceiling check FAILED (ceiling $CEILING) — these bundled files need a newer glibc:" >&2
    printf '  %s\n' "${failures[@]}" >&2
    exit 1
fi

if [ -n "$overall_max" ]; then
    echo "glibc ceiling check OK: $nfiles ELF files, highest requirement GLIBC_$overall_max ($overall_file), ceiling $CEILING" >&2
else
    echo "glibc ceiling check OK: $nfiles ELF files, no versioned glibc requirement, ceiling $CEILING" >&2
fi
[ $PRINT_MAX -eq 1 ] && echo "${overall_max:-0}"
exit 0
