#!/usr/bin/env bash
# Every tracked file that names the approved OBSBOT SDK (its file name, the
# first 8 digits of its checksum, its build-machine search path or its default
# folder) must be listed in the checklist "Adopting another OBSBOT SDK" in
# qt/packaging/README.md, and every listed file must exist: so a future SDK
# change can find every place to update. The names are read from the scripts
# that enforce them, never repeated here. Exits 77 (skipped) outside a git
# checkout.
set -uo pipefail
export LC_ALL=C                          # one sort order for sort and comm

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$HERE/../../.." && pwd)
# Skip outside this project's own checkout (an unpacked archive, even one
# inside some other git checkout): the build script must be tracked here.
command -v git >/dev/null &&
    git -C "$REPO" ls-files --error-unmatch qt/packaging/build-appimage.sh >/dev/null 2>&1 ||
    { echo "SKIP: not this project's git checkout"; exit 77; }
BUILD="$REPO/qt/packaging/build-appimage.sh"
CHECK="$REPO/qt/packaging/floor-check.sh"
DOC="$REPO/qt/packaging/README.md"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

soname=$(sed -n 's/^APPROVED_SDK_SONAME=//p' "$BUILD")
sha=$(sed -n 's/^APPROVED_SDK_SHA256=//p' "$BUILD")
runpath=$(sed -n 's/^SDK_BUILD_RUNPATH=//p' "$CHECK")
folder=$(sed -n 's|^SDK_ROOT_DEFAULT="\$REPO/\(.*\)"$|\1|p' "$BUILD")
for v in soname sha runpath folder; do
    [ -n "${!v}" ] || { echo "error: cannot read the SDK $v from the scripts" >&2; exit 2; }
done
# The folder's top part, as the docs name it.
folder_top=${folder%%/libdev*}/

# Search every tracked file that exists (a file deleted in the working tree
# names nothing). Any file that cannot be read fails the test: a silent gap in
# the search would let an unlisted mention pass.
# A tracked symbolic link is checked by its target text (the SDK folder with or
# without a trailing slash).
errs=$(mktemp); list=$(mktemp); trap 'rm -f -- "$errs" "$list"' EXIT
git -C "$REPO" ls-files -z > "$list" || { echo "error: cannot list the tracked files" >&2; exit 2; }
mapfile -d '' files < "$list"
present=(); links=()
for f in "${files[@]}"; do
    if [ -L "$REPO/$f" ]; then
        readlink -- "$REPO/$f" | grep -q -F -e "$soname" -e "${sha:0:8}" -e "$runpath" -e "${folder_top%/}" && links+=("$f")
    elif [ -e "$REPO/$f" ]; then present+=("$f")
    fi
done
[ ${#present[@]} -gt 10 ] || { echo "error: only ${#present[@]} tracked files found in $REPO" >&2; exit 2; }
found=$( { (cd "$REPO" && printf '%s\0' "${present[@]}" |
    xargs -0 grep -l -F -e "$soname" -e "${sha:0:8}" -e "$runpath" -e "$folder_top" -- 2>"$errs")
    [ ${#links[@]} -eq 0 ] || printf '%s\n' "${links[@]}"; } | sort)
[ ! -s "$errs" ] || { echo "error: could not search every tracked file:" >&2; cat "$errs" >&2; exit 2; }
listed=$(sed -n '/<!-- sdk-pin-refs:start -->/,/<!-- sdk-pin-refs:end -->/p' "$DOC" | grep -o '^- `[^`]*`' | sed 's/^- `//; s/`$//' | sort -u)
[ -n "$listed" ] || { echo "error: no checklist between the sdk-pin-refs markers in $DOC" >&2; exit 2; }

missing=$(comm -23 <(printf '%s\n' "$found") <(printf '%s\n' "$listed"))
[ -z "$missing" ] && ok "every file naming the SDK ($soname, ${sha:0:8}, its build path, $folder_top) is in the checklist" ||
    bad "files naming the SDK but missing from the checklist in qt/packaging/README.md" "$(echo $missing)"
gone=$(while read -r f; do [ -e "$REPO/$f" ] || echo "$f"; done <<< "$listed")
[ -z "$gone" ] && ok "every file in the checklist exists" || bad "checklist names files that do not exist" "$(echo $gone)"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
