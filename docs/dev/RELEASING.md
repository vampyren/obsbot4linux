# Release process & notes template

Every GitHub release uses the SAME title format and the SAME chapters, in the
same order. No ad-hoc sections, no emoji section headers.

## Title

```
v0.X.Y — Short headline (3–6 words)
```

## Body template

```markdown
## Highlights
- The features/changes a user cares about, most important first
- Hardware-verified claims say so explicitly

## Fixes
- User-visible fixes only (omit this chapter entirely for a first release —
  never leave it empty)

## Install
​```sh
chmod +x OBSBOT4Linux-x86_64.AppImage
./OBSBOT4Linux-x86_64.AppImage
​```
Hardware-validated on an OBSBOT Tiny 3 (fw X.X.X.X). To build from source instead, see [docs/INSTALL.md](https://github.com/vampyren/obsbot4linux/blob/main/docs/INSTALL.md).

## Bundled SDK notice
This AppImage bundles OBSBOT's proprietary `libdev.so` SDK for out-of-the-box convenience; the SDK is excluded from the source repository. If you are OBSBOT or object to this distribution, contact vampyren@protonmail.com and it will be removed promptly. Building from source never redistributes the SDK.

---
*Not affiliated with or endorsed by OBSBOT. Licensed EUPL-1.2.*
*Version numbers bump on every development round; public releases are cut when a feature branch merges.*

**Full changelog**: https://github.com/vampyren/obsbot4linux/compare/vPREV...vTHIS
```

## Release checklist

1. Rex's merge decision → merge `--no-ff` into `main` with `Closes #N` lines
   (or `Refs #N` while acceptance is pending); push. Hardware testing happens
   before this step on a candidate build, or (as for v0.3.2) after it on the
   release build of step 2: Rex decides which, per release.
2. Build from a clean checkout of the merged commit, with the floor check.
   `sdk/` is not in git: first put the January SDK drop in
   `sdk/old/libdev_v2.1.0_8/` (or point `OBSBOT_SDK_ROOT` at it), then run
   `OBSBOT_FLOOR_ROOT=<floor>/rootfs qt/packaging/build-appimage.sh`
   (the floor: `qt/packaging/floor/README.md`). Every run of the script first
   removes the AppImage in `dist/`: copy the release file elsewhere before any
   later build. Record the commit
   (`git rev-parse HEAD`, with `git status` clean) together with the AppImage's
   SHA-256 (`sha256sum`): the displayed version alone does not identify the
   commit, since several commits carry the same version. Check that the build
   log shows:
   - `>> SDK library: libdev.so.1.0.3 (approved, sha256 8c8bc23559e21cd5…)`: the
     script pins the approved SDK (the January build, decision 2026-09-06; see
     `docs/dev/SDK_REDROP_2026-05.md` §9), reads it from
     `sdk/old/libdev_v2.1.0_8/` and fails on anything else (it checks the
     `libdev.so` it links as well);
   - `glibc ceiling check OK`;
   - `>> loader check OK`, `>> launch OK` and `>> floor check OK` (the program
     and every plugin loaded, and the app opened its window, on Ubuntu 24.04;
     `--self-test` ran there).
   A file named `…-UNCHECKED.AppImage` did not pass the floor check: never
   publish it. The build stops with an error, and keeps that name, when no
   floor is given or the floor is not Ubuntu 24.04 with the target glibc.
3. Hardware test, if it was left for after the merge: on exactly that file
   (compare its SHA-256), not on a rebuild. Record the result against the digest.
4. Rex's publication decision. Then tag the merged commit
   (`git tag -a vX.Y.Z -m "OBSBOT4Linux vX.Y.Z — headline"`; push the tag) and
   `gh release create vX.Y.Z dist/OBSBOT4Linux-x86_64.AppImage` with the title
   and body per the template above; put the SHA-256 in the notes.
5. Delete the feature branch (local + remote).
