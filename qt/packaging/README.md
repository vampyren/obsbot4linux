# Packaging — AppImage

A self-contained **AppImage** so end users just download it, `chmod +x`, and run —
no Qt install, no build. Bundles Qt 6, the QML runtime, the platform plugins
(xcb + offscreen), and the OBSBOT SDK (`libdev.so`). Runs on any host with
**glibc 2.39 or newer** with that generation's C++ runtime and GLib (Ubuntu 24.04 /
Mint 22 and later; any rolling distro). GLib, the PulseAudio client library, the
C++ runtime and the GPU/X11 libraries come from the user's system. It mounts
itself with the FUSE helper `fusermount3` (package `fuse3`) or `fusermount`, not `libfuse2`
(`docs/INSTALL.md` §2).

> **Release artifact:** `dist/OBSBOT4Linux-x86_64.AppImage`, produced only
> once the floor check below passes; the release steps are in
> `docs/dev/RELEASING.md`. Just `chmod +x` and run it.

## Build it (one command, on a real desktop)

```sh
OBSBOT_FLOOR_ROOT=/path/to/floor-ubuntu-24.04/rootfs qt/packaging/build-appimage.sh   # release build
OBSBOT_SKIP_FLOOR_CHECK=1 qt/packaging/build-appimage.sh                              # development build
```

Output: `dist/OBSBOT4Linux-x86_64.AppImage` once the floor check (below) passes.
A development build skips that check and is named
`dist/OBSBOT4Linux-x86_64-UNCHECKED.AppImage`, so it cannot be mistaken for a
release; with neither variable set the build stops before the check. Then:

```sh
chmod +x dist/OBSBOT4Linux-x86_64.AppImage
dist/OBSBOT4Linux-x86_64.AppImage            # runs on KDE and GNOME
dist/OBSBOT4Linux-x86_64.AppImage --self-test
```

The script: builds Release → installs into an `AppDir` → bundles the SDK library
the binary links → runs `linuxdeploy` + the Qt plugin (which auto-scans `qml/` for
the QML modules to include) → prunes host-provided libraries → checks the glibc
ceiling → installs `AppRun` → emits the AppImage → runs the floor check on it. It downloads `linuxdeploy`,
`linuxdeploy-plugin-qt` and `appimagetool` into `qt/packaging/tools/` on first run.

**Which SDK:** only the approved build ships — currently the January 2026
`libdev.so.1.0.3` (decision 2026-09-06, `docs/dev/SDK_REDROP_2026-05.md` §9),
pinned by name and SHA-256 (`APPROVED_SDK_SONAME` / `APPROVED_SDK_SHA256` in the
script). It is read from `sdk/old/libdev_v2.1.0_8/linux/x86_64-release/` by
default, because `sdk/libdev_v2.1.0_8/` now holds the unapproved May re-release;
`OBSBOT_SDK_ROOT` can point at another copy of the same drop. The build fails
before compiling if that file, or the `libdev.so` the build links, is missing or
its SHA-256 differs, and later if the
binary links another SDK library or any other `libdev.so*` ends up anywhere in
the AppDir. The log shows `>> SDK library: libdev.so.1.0.3 (approved, sha256
8c8bc23559e21cd5…)`. The copy inside the AppImage has a different SHA-256
(`f7ef6d6f…`): linuxdeploy strips its debug information and
replaces the empty last entry of its library search path (RUNPATH) with
`$ORIGIN`; the code is the approved build's.

Builds from source (CMake, and the repo-root `./obsbot4linux` launcher) use the
same January drop by default; `-DSDK_ROOT=…` selects another drop on purpose,
and the configure output then warns that it is not the release SDK
(`qt/cmake/ObsbotSdk.cmake`, which reads the checksum from this script).

#### Adopting another OBSBOT SDK
A deliberate change: first record the decision (as `docs/dev/SDK_REDROP_2026-05.md`
§9 did). Every tracked file that names the current SDK's file name, checksum,
build-machine search path or default folder is listed below;
`tests/test-sdk-pin-refs.sh` (run by `ctest`) fails if a file names them
without being listed here, or if a listed file is gone.

<!-- sdk-pin-refs:start -->
Change (these enforce the choice):
- `qt/packaging/build-appimage.sh` — `APPROVED_SDK_SONAME`, `APPROVED_SDK_SHA256` (the only copy of the checksum; CMake reads it from here) and `SDK_ROOT_DEFAULT`, the drop's folder
- `qt/CMakeLists.txt` — `OBSBOT_SDK_DEFAULT_ROOT`, the source-build default
- `qt/packaging/floor-check.sh` — `SDK_BUILD_RUNPATH` (read the new file's own RUNPATH with `readelf -d`) and the file name in its exception
- `qt/packaging/tests/test-floor-check.sh` — `SDK_RP` and the file name
- `qt/cmake/ObsbotSdk.cmake` — its messages name the January 2026 build (the checksum and file name it reads from `build-appimage.sh`)

Update (they state it as current fact):
- `qt/packaging/README.md` — this section, and the floor check's search-path rule
- `docs/INSTALL.md` — the SDK layout (section 1) and the AppImage build (section 3)
- `README.md` — the source-build SDK folder and the SDK section
- `docs/dev/RELEASING.md` — the build log line to expect
- `obsbot4linux` — the launcher's comment on the default folder
- `qt/README.md` — the build section's default folder
- `qt/tests/test-sdk-select.sh` — its expected messages, which name the January 2026 build as `ObsbotSdk.cmake`'s do
- `docs/dev/OBSBOT_CLAUDE.md` — the build section's note on the default drop
- `qt/packaging/tests/test-build-sdk-refusal.sh` — where it reads the approved drop from

Use the name only as a sample (no change needed):
- `qt/packaging/tests/test-appdir-lib.sh`

Historical records (leave as written):
- `docs/dev/SDK_REDROP_2026-05.md`
- `docs/dev/SDK_PROBE_REPORT.md`
- `docs/dev/GUI_POC_REPORT.md`

Older prototypes, not shipped (update only if they are revived):
- `gui/README.md`
- `gui/Makefile`
- `sdk-probe/README.md`
- `sdk-probe/Makefile`
- `sdk-probe/CMakeLists.txt`
<!-- sdk-pin-refs:end -->

The release notes (drafted outside the repository) also name the SDK.

### Runtime ceilings and host libraries (issue #15)
Every bundled ELF must run on **glibc 2.39** (`GLIBC_CEILING` in the script) and
on the C++ runtime of the same reference distro, Ubuntu 24.04 (`GLIBCXX 3.4.33`,
`CXXABI 1.3.15`, `GCC 14.0.0` — `libstdc++`/`libgcc_s` come from the user's
system too). `check-glibc-ceiling.sh` reads each file's version-needs table and
the build **fails**, naming each file and the version it needs, if anything is
newer (unknown tags in those families fail too). Libraries copied from a newer build machine are
what trip it, so these come from the user's system instead, like the GPU stack:

- **GLib** (`libglib`/`libgio`/`libgobject`/`libgmodule`/`libgthread`) — v0.3.1
  shipped the build host's GLib, which needed glibc 2.43.
- **PulseAudio client** (`libpulse`, its private `libpulsecommon`) — linked by Qt
  Multimedia; its bundled codec chain (`libsndfile` → `libmp3lame`, …) drifted
  to glibc 2.43 after a host update.

Libraries only those pulled in are dropped too, once nothing else bundled needs
them. These steps live in `appdir-lib.sh` (lists and reasons at the top).

GLib does not version its symbols, so the glibc check cannot see a GLib function
that is too new; the floor check below can.

### Floor check: the finished AppImage on Ubuntu 24.04
`floor-check.sh FLOOR_ROOTFS 2.39 APPIMAGE` unpacks the AppImage and runs it on
the oldest supported system — an unpacked Ubuntu 24.04 (glibc 2.39, GLib 2.80,
PulseAudio 16.1, GCC 14 C++ runtime) — inside bubblewrap: read-only, no network,
no root, none of the build machine's libraries. The build runs it on the final
file and fails if any step fails:

1. The floor really is Ubuntu 24.04 with glibc 2.39.
2. Ubuntu's own loader, with eager binding (every symbol resolved up front),
   loads the executable. Then each plugin (`usr/plugins`, `usr/qml`) is opened
   in the started app, its libraries already loaded and initialised, with
   `dlopen(RTLD_NOW | RTLD_LOCAL)`: locally, like Qt, and with eager binding,
   which is stricter than Qt's usual lazy binding. A small probe,
   [`floor/late-load.c`](floor/late-load.c), compiled at check time (so the
   check needs a C compiler), does this in place of the app's `main()`, one
   plugin per run. A missing library, symbol or symbol version fails, naming
   the file — whatever its cause: a newer GLib function, a newer PulseAudio
   symbol version, a prebuilt component built elsewhere, or a plugin built
   against a different copy of a library the app loads at startup, or a library
   lookup that depends on the working directory. Before any run, every bundled
   file is refused if it names a needed library by a relative path (`lib/…`,
   `../…`) or an absolute one (a build-machine path), or has a relative or
   empty entry in its library search path (RPATH/RUNPATH), or an absolute one
   (a build-machine path). `$ORIGIN` entries are fine. One exception: the
   January SDK's `usr/lib/libdev.so.1.0.3` may keep exactly the absolute entry
   OBSBOT built it with (the build pins OBSBOT's original file by checksum;
   linuxdeploy strips it and fills that empty last RUNPATH entry with
   `$ORIGIN`; see above); any other file or entry is
   refused. (Each plugin
   is opened on its own: a clash between two plugins that bring different
   copies of one library is not covered.) Every bundled
   library must be loaded by one of those runs; a library nothing loads (today
   5 left over from libraries the system provides) is opened on its own and
   listed. An ELF anywhere else, or a path with whitespace or `:`, fails.
3. The real `AppRun` (with its pre-check) opens the main window on a virtual
   display and the app is still running 4 seconds later; its memory map must
   show the executable, and every bundled ELF it maps must be one step 2 checked
   (mapped data files such as fonts are skipped); Qt must report no bundled
   plugin it failed to load; and `--self-test` must end with "no camera" (exit 3)
   within 60 seconds. The whole launch has a hard time limit, so a stuck app
   fails the check instead of stalling the build.

On the v0.3.1 AppImage it fails at step 2 with exactly the #15 error
(`GLIBC_2.43` needed by the bundled GLib). It takes about 20 seconds.

**The floor system** is made by `floor/make-floor.sh DEST [DEB_DIR]` from the
official Ubuntu Base 24.04.5 image (SHA-256 pinned) plus `floor/packages.txt`;
see [`floor/README.md`](floor/README.md). It lives outside the repository.

To repeat the check on any AppImage:

```sh
qt/packaging/floor-check.sh /path/to/floor-ubuntu-24.04/rootfs 2.39 OBSBOT4Linux-x86_64.AppImage
```

### Startup pre-check (`AppRun`)
`AppRun` is a small POSIX shell script. Before starting the app it checks,
offline: the host glibc against the payload's real requirement (embedded at
build time), and a loader dry-run (`ldd`) of the binary and — for a plain launch
with no arguments, when xcb is the app's only platform — the xcb platform plugin.
Missing or too-old libraries produce a clear message with install or update commands (plus a desktop notification via `notify-send`,
when it is installed and there is no terminal) and exit 127. Anything it cannot determine (non-glibc host, no `ldd`)
falls through to a normal start. Bypass: `OBSBOT4LINUX_SKIP_PREFLIGHT=1`.

Tests: `ctest` runs `tests/test-glibc-ceiling.sh`, `tests/test-apprun.sh`,
`tests/test-appdir-lib.sh` and `tests/test-floor-check.sh --unit`, and for the
SDK choice `qt/tests/test-sdk-select.sh`, `tests/test-sdk-pin-refs.sh` (the
checklist above; reported as skipped outside this project's git checkout),
`tests/test-sdk-pin-refs-cases.sh` (that checker's own cases, in temporary
repositories), and `tests/test-build-sdk-refusal.sh` (the release
build's SDK refusal; skipped without the January drop in `sdk/old/`). The floor
check's own fixture tests (`tests/test-floor-check.sh --floor`, ctest
`appimage_floor_loader`) need a floor: set `OBSBOT_FLOOR_ROOT`, otherwise ctest
reports them as skipped.

### Requirements on the build machine
- `cmake`, a C++ compiler, and **Qt 6 dev** (`qmake` on PATH).
  - Arch/CachyOS: `sudo pacman -S --needed cmake qt6-base qt6-declarative`
- Standard desktop X11/xcb client libraries (present on any KDE/GNOME install) —
  the Qt `xcb` platform plugin links them. On a **headless** box they may be
  missing (e.g. `libxcb-cursor.so.0`) and the deploy step will say
  `Could not find dependency: …` — build on a normal desktop instead.
- Non-PATH Qt (e.g. an aqt install): pass `QMAKE=… CMAKE_PREFIX_PATH=…`.

### Platform: xcb by default (runs everywhere)
The AppImage ships the **xcb** platform plugin, which runs natively under X11 and
via XWayland under Wayland — so it works on KDE and GNOME out of the box. The
GPU/GL stack (`libGL`/`libEGL`/`libGLX`/`libgbm`/`libdrm`) is **deliberately not
bundled** so the host's GPU driver provides it (bundling it breaks GL context
creation → `QRhiGles2: Failed to create context` → SIGABRT).

Native Wayland is not supported in the AppImage (v0.3.2 ships X11/xcb only).
`WITH_WAYLAND=1` adds the Wayland plugins, but `linuxdeploy-plugin-qt` does not
bundle the wayland-egl graphics-integration plugin, so such a build, when forced
onto native Wayland (`OBSBOT_QT_PLATFORM=wayland`), aborts with "Failed to load
client buffer integration: wayland-egl". Inside an AppImage the app replaces an
unset `QT_QPA_PLATFORM`, or one containing `wayland`, with xcb, keeps any other value, and
`OBSBOT_QT_PLATFORM` overrides both. The floor
check would reject the Wayland plugins (its Ubuntu 24.04 system lacks
`libwayland-cursor`). xcb via XWayland is the supported path.

If a specific GPU/driver still can't create a GL context, force software
rendering at runtime:
```sh
QT_QUICK_BACKEND=software ./OBSBOT4Linux-x86_64.AppImage
```

## Where settings live

The installed app stores settings per-user (XDG), not in the repo:
```
~/.config/obsbot4linux/obsbot4linux.json
```
`$XDG_CONFIG_HOME` replaces `~/.config` when it is set to an absolute path.
Override with `OBSBOT4LINUX_CONFIG=/path`.

## Icon

`icons/obsbot4linux.svg` (source) + PNGs at 16–512 px, regenerable with
`python packaging/make_icon.py` (needs Pillow). The coral OBSBOT ring on obsidian.

## Headless build note

Release builds are made on a desktop. A headless box can lack a few X11/xcb
client libs the Qt `xcb` plugin links (`libxcb-cursor.so.0`,
`libxkbcommon-x11.so.0`, …); install them (`libxcb-cursor0`,
`libxkbcommon-x11-0` on Ubuntu) or stage them onto `LD_LIBRARY_PATH` before
running. On a normal KDE/GNOME desktop they are already installed.

The build host may run a newer glibc than 2.39 (it is Ubuntu 26.04 today); the
ceiling check and the floor check are what keep the AppImage within 2.39.

A Flatpak manifest can be added later if Flathub distribution is wanted.
