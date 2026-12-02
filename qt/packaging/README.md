# Packaging — AppImage

A self-contained **AppImage** so end users just download it, `chmod +x`, and run —
no Qt install, no build. Bundles Qt 6, the QML runtime, the platform plugins
(xcb + offscreen), and the OBSBOT SDK (`libdev.so`). Runs on any host with
**glibc 2.39 or newer** with that generation's C++ runtime and GLib (Ubuntu 24.04 /
Mint 22 and later; any rolling distro).

> **Prebuilt artifact:** `dist/OBSBOT4Linux-x86_64.AppImage` (validated:
> loads the full GUI headless with no errors; `--self-test` runs discovery +
> clean shutdown against the bundled SDK). Just `chmod +x` and run it.

## Build it (one command, on a real desktop)

```sh
qt/packaging/build-appimage.sh
```

Output: `dist/OBSBOT4Linux-x86_64.AppImage`. Then:

```sh
chmod +x dist/OBSBOT4Linux-x86_64.AppImage
dist/OBSBOT4Linux-x86_64.AppImage            # runs on KDE and GNOME
dist/OBSBOT4Linux-x86_64.AppImage --self-test
```

The script: builds Release → installs into an `AppDir` → bundles the SDK library
the binary links → runs `linuxdeploy` + the Qt plugin (which auto-scans `qml/` for
the QML modules to include) → prunes host-provided libraries → checks the glibc
ceiling → installs `AppRun` → emits the AppImage. It downloads `linuxdeploy`,
`linuxdeploy-plugin-qt` and `appimagetool` into `qt/packaging/tools/` on first run.

**Which SDK:** only the approved build ships — currently the January 2026
`libdev.so.1.0.3`, pinned by name and SHA-256 (`APPROVED_SDK_*` in the script),
read from `sdk/old/libdev_v2.1.0_8/` by default (`OBSBOT_SDK_ROOT` points
elsewhere). The build fails if that file is missing or different, if the binary
links another SDK library, or if any other `libdev.so*` ends up in the AppDir.
Adopting a different SDK means changing those two pinned lines on purpose.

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
that is too new. The build therefore also checks every symbol the payload takes
from those host libraries against the oldest supported host's copies —
`host-abi/ubuntu-24.04.symbols` (GLib 2.80, PulseAudio 16.1), regenerated with
`host-abi/make-reference.sh ROOTFS LABEL OUTFILE` — and fails, naming the file and symbol, otherwise.

### Startup pre-check (`AppRun`)
`AppRun` is a small POSIX shell script. Before starting the app it checks,
offline: the host glibc against the payload's real requirement (embedded at
build time), and a loader dry-run (`ldd`) of the binary and — for a plain launch
with no arguments, when xcb is the app's only platform — the xcb platform plugin.
Missing or too-old libraries produce a clear message with install or update commands (plus a desktop notification via `notify-send`,
when it is installed and there is no terminal) and exit 127. Anything it cannot determine (non-glibc host, no `ldd`)
falls through to a normal start. Bypass: `OBSBOT4LINUX_SKIP_PREFLIGHT=1`.

Tests: `ctest` runs `tests/test-glibc-ceiling.sh`, `tests/test-apprun.sh` and
`tests/test-appdir-lib.sh`.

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

Native Wayland is opt-in (`WITH_WAYLAND=1`), but note `linuxdeploy-plugin-qt` does
not bundle the wayland-egl graphics-integration plugin, so a native-Wayland build
can fail with "Failed to load client buffer integration wayland-egl". xcb via
XWayland is the reliable default.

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
Override with `OBSBOT4LINUX_CONFIG=/path`.

## Icon

`icons/obsbot4linux.svg` (source) + PNGs at 16–512 px, regenerable with
`python packaging/make_icon.py` (needs Pillow). The coral OBSBOT ring on obsidian.

## Sandbox build note

The prebuilt `dist/` AppImage was assembled in a headless CI VM. That box lacks a
few X11/xcb client libs the Qt `xcb` plugin bundles (`libxcb-cursor.so.0`,
`libxkbcommon-x11.so.0`, …) — on a **normal desktop these are already installed**,
so `build-appimage.sh` just works. To reproduce in a headless environment, stage
the missing libs onto `LD_LIBRARY_PATH` before running (they were pulled from the
distro's own runtime + the `libxcb-cursor0` package). On a real KDE/GNOME desktop
you don't need any of that.

The build host may run a newer glibc than 2.39 (it is Ubuntu 26.04 today); the
ceiling check is what keeps the AppImage within 2.39.

A Flatpak manifest can be added later if Flathub distribution is wanted.
