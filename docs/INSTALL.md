# Installation & Build Guide

OBSBOT4Linux — native Linux (Qt 6 / QML). This covers the SDK
requirement, the prebuilt AppImage, building from source, and troubleshooting.

---

## 1. The OBSBOT SDK (required, not included)

This app links OBSBOT's proprietary **`libdev`** SDK. It is **not** distributed
with this repository — you must obtain it from OBSBOT and place it under `sdk/`.

The releases use the **January 2026** build of the SDK (`libdev.so.1.0.3`), and
so does a build from source by default. It is expected here:

```
sdk/
└── old/
    └── libdev_v2.1.0_8/
        ├── include/            # dev/dev.hpp, dev/devs.hpp, util/comm.hpp
        └── linux/
            └── x86_64-release/
                ├── libdev.so
                ├── libdev.so.1
                └── libdev.so.1.0.3
```

OBSBOT later re-released the SDK under the same `libdev_v2.1.0_8` name with a
different library (May 2026, `libdev.so.1.0.0`), which this project has not
adopted (`docs/dev/SDK_REDROP_2026-05.md`). If you only have that drop, or keep
the January one elsewhere, point the build at it explicitly:

```sh
cmake -S qt -B qt/build -DSDK_ROOT=/absolute/path/to/libdev_v2.1.0_8
```

The configure step names the SDK it uses: `OBSBOT SDK: the January 2026 build
the releases ship`, or a warning that the chosen drop is not that build. Without
the January drop in its place and without `-DSDK_ROOT`, it stops and says where
the drop is expected. Before v0.3.2 a source build used
`sdk/libdev_v2.1.0_8/` (since 2026-05 the May drop); a build folder from
v0.3.1 or earlier switches to the January drop at its next configure, and stops
there if that drop is missing, until it is in place or `-DSDK_ROOT` selects
another. A folder configured with `-DSDK_ROOT` (or by a pre-release
development build that stored the May drop) keeps the drop it remembers, with the
warning when that is not the January build; delete the folder to return to the
default. The check runs when
a build folder is configured. **If you replace SDK files in place** (copy another
drop over the folder in use), **use a fresh build folder** (delete it, or pass a
new `-B`): an existing one may not notice the change, and could link the new
library with code compiled against the old headers.

The `sdk/` folder is git-ignored, so it never gets committed or published.

---

## 2. Prebuilt AppImage (easiest)

For 64-bit Linux with **glibc 2.39 or newer**, GCC 14's C++ runtime
(`libstdc++`) and GLib 2.80 or newer — the baseline of Ubuntu 24.04. It is built
for Arch/CachyOS and other rolling distros, Ubuntu 24.04+, Linux Mint 22+,
Debian 13+ and Fedora 40+. **Tested for v0.3.2 and v0.3.3:** Ubuntu 24.04.5
(the release check below) and an Ubuntu 26.04 GNOME desktop. **v0.3.3 on
CachyOS:** Verified on CachyOS KDE Plasma with an OBSBOT Tiny 3 (firmware 6.6.9.1). The published AppImage launched, detected the camera, and woke it from sleep. Both built-in preview modes showed live video when selected, and the camera responded to movement controls. Linux Mint 22.3 still awaits direct confirmation.

```sh
chmod +x OBSBOT4Linux-x86_64.AppImage
./OBSBOT4Linux-x86_64.AppImage

# confirm it sees your camera (headless, no window):
./OBSBOT4Linux-x86_64.AppImage --self-test
```

The AppImage bundles Qt, the QML runtime and the OBSBOT SDK; it uses your
system's GPU/OpenGL, X11/xcb, GLib and PulseAudio client libraries (usually
present on a KDE or GNOME desktop; a few, such as `libxcb-cursor0` or the OpenGL
library `libopengl0`, are missing on some minimal installs, and the start-up
check below names the package to install; it runs on Wayland via XWayland).
Nothing is installed system-wide.

**Changed in v0.3.2 (#15).** The v0.3.1 AppImage did not start on Ubuntu 24.04
(`version 'GLIBC_2.43' not found (required by …/libglib-2.0.so.0)`): it bundled
the build machine's GLib, which needed glibc 2.43. Now:
- the minimum is **glibc 2.39** (Ubuntu 24.04, and so Mint 22, which is built
  on it); every release build is checked on an Ubuntu 24.04 system before it is
  published;
- **GLib** and the **PulseAudio client library** (`libpulse`) come from your
  system, like the graphics drivers, instead of being bundled.

**If something is missing or too old**, the AppImage says so before starting,
instead of failing with a loader error. For example, on Ubuntu without the
PulseAudio client library:

```text
OBSBOT4Linux cannot start on this system.

  Missing system library: libpulse.so.0
    Arch / CachyOS / Manjaro:  sudo pacman -S libpulse
    Debian / Ubuntu / Mint:    sudo apt install libpulse0
    Fedora:                    sudo dnf install pulseaudio-libs
  Fix the problems above, then start OBSBOT4Linux again.

To skip this check: OBSBOT4LINUX_SKIP_PREFLIGHT=1 ./OBSBOT4Linux-x86_64.AppImage
```

A too-old glibc gets the same heading with "This AppImage needs glibc 2.39 or
newer" and advice to upgrade the distribution; a library that is present but
too old is named with the version it lacks. Install commands are given for the
libraries it knows (GLib, PulseAudio client, xcb-cursor, xkbcommon-x11, the
C++ runtime, OpenGL); for any other library it shows how to search for the package
that provides it. Launched from a file manager, it also shows a desktop notification if
`notify-send` (libnotify) is installed. It exits with status 127 either way.
(This check covers the program itself and, for a plain launch without
arguments on the default xcb platform, the X11/xcb libraries. With arguments, a
missing xcb library shows up as Qt's generic "could not load the Qt platform
plugin xcb" error instead; `QT_DEBUG_PLUGINS=1` names the missing library. A
library needed only by an optional feature's plugin is reported by Qt when that
feature is first used.)

**Starting it, and FUSE.** Make the file executable and start it directly:
`chmod +x OBSBOT4Linux-x86_64.AppImage`, then `./OBSBOT4Linux-x86_64.AppImage`
(or double-click it). It mounts itself through FUSE. It does **not** need the old
FUSE 2 library (`libfuse2`): it only needs the FUSE mount helper, `fusermount3`
(package `fuse3`) or `fusermount`, which desktop installs normally have, and
`/dev/fuse`. Verified on Ubuntu 26.04 (fuse3 3.18): it mounted with only
`fusermount3` available, and the app opened its window; with no mount helper at
all it stops with `No suitable fusermount binary found on the $PATH`.
(Not yet tried on a real Ubuntu 24.04 or Mint desktop.)

If mounting fails (that message, `Cannot mount AppImage, please check your FUSE
setup`, or a container or sandbox without FUSE):
- install the helper: `sudo apt install fuse3` (Debian/Ubuntu/Mint),
  `sudo pacman -S fuse3` (Arch/CachyOS), `sudo dnf install fuse3` (Fedora);
- or run it without FUSE: it unpacks itself to a temporary folder each time
  and starts from there (verified: no mount helper is used, the self-test runs):

  ```sh
  ./OBSBOT4Linux-x86_64.AppImage --appimage-extract-and-run
  ```

- or unpack it once and start the unpacked copy:

  ```sh
  ./OBSBOT4Linux-x86_64.AppImage --appimage-extract    # creates ./squashfs-root
  ./squashfs-root/AppRun
  ```

**GL fallback:** if a specific GPU/driver can't create an OpenGL context, force
software rendering:

```sh
QT_QUICK_BACKEND=software ./OBSBOT4Linux-x86_64.AppImage
```

---

## 3. Build from source

### Dependencies

**Arch / CachyOS**
```sh
sudo pacman -S --needed cmake qt6-base qt6-declarative qt6-multimedia qt6-wayland
# optional: ttf-jetbrains-mono (chrome font), ffmpeg (external preview)
```

**Ubuntu / Debian**
```sh
sudo apt install cmake g++ \
  qt6-base-dev qt6-declarative-dev \
  qml6-module-qtquick qml6-module-qtquick-controls \
  qml6-module-qtquick-layouts qml6-module-qtquick-window \
  qt6-multimedia-dev qml6-module-qtmultimedia \
  qt6-wayland
```

**Fedora**
```sh
sudo dnf install cmake gcc-c++ qt6-qtbase-devel qt6-qtdeclarative-devel qt6-qtwayland
```

Requires **Qt 6.5+** and **CMake 3.21+**.

### Build & run

The repo-root launcher builds on first run and launches with the right library
paths and platform:

```sh
./obsbot4linux
```

or manually:

```sh
cmake -S qt -B qt/build -DCMAKE_BUILD_TYPE=Release
cmake --build qt/build -j
./qt/build/obsbot4linux
```

The binary is linked with an rpath to the SDK drop CMake selected (section 1),
so there is no global SDK install and no `sudo`.

### Hardware-free tests

```sh
ctest --test-dir qt/build --output-on-failure         # some skip: without git or outside a git checkout, without OBSBOT_FLOOR_ROOT, or (in a -DSDK_ROOT build) without the January SDK in sdk/old/
./qt/build/obsbot4linux --self-test         # discovery + clean shutdown
QT_QPA_PLATFORM=offscreen ./qt/build/obsbot4linux   # load the full UI headless
```

### Build your own AppImage

```sh
# a build for yourself: skips the release check
OBSBOT_SKIP_FLOOR_CHECK=1 qt/packaging/build-appimage.sh   # → dist/OBSBOT4Linux-x86_64-UNCHECKED.AppImage
# a release build: checked on an Ubuntu 24.04 test system (qt/packaging/floor/README.md)
OBSBOT_FLOOR_ROOT=<floor>/rootfs qt/packaging/build-appimage.sh   # → dist/OBSBOT4Linux-x86_64.AppImage
```

On a normal desktop the first needs no extra setup; it bundles Qt + the SDK and
prunes host GL/X11 libraries so the target's own drivers are used. With neither
variable set, the build stops after packing and leaves the `…-UNCHECKED` file.

The AppImage build accepts **only the SDK the releases ship**: the January 2026
drop, whose `libdev.so.1.0.3` (the file the app loads) and `libdev.so` (the file
the build links) must both match its SHA-256. It looks for that drop in
`sdk/old/libdev_v2.1.0_8/` (or wherever `OBSBOT_SDK_ROOT` points) and stops
with an error for any other SDK, including the newer May 2026 drop OBSBOT
currently distributes under the same `libdev_v2.1.0_8` name. Each run first
removes any earlier AppImage in `dist/`, so copy one you want to keep. With only the May
drop, build and run from source with `-DSDK_ROOT` (section 1). Details and
options (e.g. `WITH_WAYLAND=1`): `qt/packaging/README.md`.

---

## 4. Running & permissions

- **No sudo needed.** SDK USB discovery works unprivileged; you just need to be in
  the `video` group (default on most distros): `groups | grep video`.
- **`ffplay` preview** is optional — install `ffmpeg` to enable the preview button.
  It opens the camera in a separate window and will conflict with a browser / OBS /
  Meet using the camera at the same time.
- **Config** is stored per-user at
  `~/.config/obsbot4linux/obsbot4linux.json`
  (`$XDG_CONFIG_HOME` instead of `~/.config` when it is set to an absolute path); override with `OBSBOT4LINUX_CONFIG=/path/to/file`.

---

## 5. Troubleshooting

| Symptom | Fix |
|---|---|
| `The January 2026 OBSBOT SDK … was not found` at configure | Place the January drop in `sdk/old/libdev_v2.1.0_8/` (section 1), or select another drop with `-DSDK_ROOT=…`. |
| `libdev.so not found at …` at configure | The folder given with `-DSDK_ROOT` has no `linux/x86_64-release/libdev.so`; check the path. |
| Camera not detected (`--self-test` says NO DEVICE) | Check USB; ensure you're in the `video` group; close other apps holding the camera. |
| AppImage won't mount (`Cannot mount AppImage` / `No suitable fusermount binary`) | Install `fuse3` (it needs the `fusermount3` or `fusermount` helper, not libfuse2), or run it with `--appimage-extract-and-run` (section 2). |
| `OBSBOT4Linux cannot start on this system` — missing system library | Install the package it names (e.g. `glib2` / `libpulse` on Arch). |
| `OBSBOT4Linux cannot start on this system` — glibc too old | The AppImage needs glibc 2.39+; use a newer distro release or build from source. |
| `QRhiGles2: Failed to create context` | `QT_QUICK_BACKEND=software ./…AppImage`. |
| Wants a specific platform | Source build: `QT_QPA_PLATFORM=xcb` (or `wayland`) before the binary. AppImage: X11/xcb only (XWayland on a Wayland desktop); a `QT_QPA_PLATFORM` containing `wayland` is replaced with xcb, and native Wayland is not available (`qt/packaging/README.md`). |
| Preview shows MJPEG warnings | Harmless camera-stream quirks; the app runs `ffplay -loglevel error` to hide them. |
