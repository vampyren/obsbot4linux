#!/usr/bin/env bash
# Tests test-sdk-pin-refs.sh itself, on a small stand-in project in a temporary
# git repository: a complete checklist passes; an unlisted mention, a listed
# file that is gone, an unreadable file and a link to the SDK folder fail; a
# tracked file deleted in the working tree is skipped, as is a copy that is
# not this project's checkout (an archive inside another git checkout).
set -uo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CHECKER="$HERE/test-sdk-pin-refs.sh"
command -v git >/dev/null || { echo "SKIP: git not found"; exit 77; }
# The test repositories ignore the user's git settings (signing, hooks), and
# inherited repository settings (GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, ...)
# can never point a commit here at the caller's repository.
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
T=$(mktemp -d)
trap 'chmod -R u+rwx -- "$T" 2>/dev/null; rm -rf -- "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

# make_project DIR: the scripts the checker reads, a checklist, and filler files.
make_project() {
    local d=$1
    mkdir -p "$d/qt/packaging/tests" "$d/docs"
    cp -- "$CHECKER" "$d/qt/packaging/tests/test-sdk-pin-refs.sh"
    printf '%s\n' '#!/bin/sh' 'APPROVED_SDK_SONAME=libdev.so.9.9.9' \
        'APPROVED_SDK_SHA256=abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789' \
        'SDK_ROOT_DEFAULT="$REPO/sdk/vault/libdev_x"' > "$d/qt/packaging/build-appimage.sh"
    printf '%s\n' '#!/bin/sh' 'SDK_BUILD_RUNPATH=/build/machine/lib:' > "$d/qt/packaging/floor-check.sh"
    printf '%s\n' '# Packaging' '<!-- sdk-pin-refs:start -->' \
        '- `qt/packaging/build-appimage.sh`' '- `qt/packaging/floor-check.sh`' \
        '- `qt/packaging/README.md`' '- `docs/install.md`' '<!-- sdk-pin-refs:end -->' \
        'The default folder is sdk/vault/.' > "$d/qt/packaging/README.md"
    echo "Put libdev.so.9.9.9 in place." > "$d/docs/install.md"
    for i in $(seq 1 12); do echo "filler $i" > "$d/docs/filler-$i.txt"; done
}
# run DIR: run the checker there; sets rc and out.
run() { out=$(bash "$1/qt/packaging/tests/test-sdk-pin-refs.sh" 2>&1); rc=$?; }

P="$T/proj"; make_project "$P"
git -C "$P" init -q && git -C "$P" add -A && git -C "$P" -c user.name=t -c user.email=t@t commit -qm init ||
    { echo "error: cannot create the test repository" >&2; exit 2; }

run "$P"
[ $rc -eq 0 ] && ok "a complete checklist passes" || bad "complete" "rc=$rc $out"

echo "uses abcdef01 too" > "$P/docs/filler-3.txt"
run "$P"
[ $rc -eq 1 ] && [[ $out == *"missing from the checklist"* ]] && [[ $out == *docs/filler-3.txt* ]] &&
    ok "an unlisted file naming the SDK fails" || bad "unlisted" "rc=$rc $out"

if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$P/docs/filler-3.txt"
    run "$P"
    [ $rc -eq 2 ] && [[ $out == *"could not search every tracked file"* ]] &&
        ok "an unreadable file stops the check instead of passing" || bad "unreadable" "rc=$rc $out"
    chmod 644 "$P/docs/filler-3.txt"
else
    ok "an unreadable file stops the check (skipped as root: every file is readable)"
fi
echo "filler 3" > "$P/docs/filler-3.txt"

mv "$P/docs/install.md" "$T/install.md"
run "$P"
[ $rc -eq 1 ] && [[ $out == *"checklist names files that do not exist"* ]] &&
    ok "a listed file that is gone fails" || bad "gone" "rc=$rc $out"
mv "$T/install.md" "$P/docs/install.md"

mv "$P/docs/filler-5.txt" "$T/filler-5.txt"
run "$P"
[ $rc -eq 0 ] && ok "a tracked file deleted in the working tree is skipped" || bad "deleted unlisted" "rc=$rc $out"
mv "$T/filler-5.txt" "$P/docs/filler-5.txt"

ln -s ../sdk/vault "$P/docs/current-sdk"
mkdir -p "$P/sdk/vault/libdev_x"
git -C "$P" add docs/current-sdk && git -C "$P" -c user.name=t -c user.email=t@t commit -qm link
run "$P"
[ $rc -eq 1 ] && [[ $out == *docs/current-sdk* ]] &&
    ok "a tracked link to the SDK folder is found by its target" || bad "symlink" "rc=$rc $out"
git -C "$P" rm -q docs/current-sdk && git -C "$P" -c user.name=t -c user.email=t@t commit -qm unlink
run "$P"
[ $rc -eq 0 ] && ok "...and passes again once the link is gone" || bad "after removing the link" "rc=$rc $out"

if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$P/docs/locked"; echo "names abcdef01" > "$P/docs/locked/note.txt"
    git -C "$P" add docs/locked/note.txt && git -C "$P" -c user.name=t -c user.email=t@t commit -qm locked
    chmod 000 "$P/docs/locked"
    run "$P"
    [ $rc -eq 2 ] && [[ $out == *"cannot be entered"* ]] &&
        ok "a file in a folder that cannot be entered stops the check" || bad "locked folder" "rc=$rc $out"
    chmod 755 "$P/docs/locked"
else
    ok "a file in a folder that cannot be entered stops the check (skipped as root)"
fi

cp "$P/.git/index" "$T/index.bak"; printf 'broken' > "$P/.git/index"
run "$P"
[ $rc -eq 2 ] && ok "a broken git index is an error, not a skip" || bad "broken index" "rc=$rc $out"
cp "$T/index.bak" "$P/.git/index"

O="$T/other"; mkdir -p "$O/unpacked"; git -C "$O" init -q
make_project "$O/unpacked"
run "$O/unpacked"
[ $rc -eq 77 ] && ok "an unpacked copy inside another git checkout is skipped" || bad "archive" "rc=$rc $out"

echo "# $pass passed, $fail failed"
[ $fail -eq 0 ]
