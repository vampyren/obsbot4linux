# OBSBOT4Linux

**Unofficial Linux control app for OBSBOT cameras.**

A clean, native Linux desktop control panel for OBSBOT PTZ webcams — pan / tilt / zoom, AI tracking, presets, image tuning and more, in a focused single-window "operator console." Currently supports the **OBSBOT Tiny 3**; built to grow to other OBSBOT models.

> Not affiliated with or endorsed by OBSBOT. "OBSBOT" is a trademark of its owner; this is an independent, community-built control app.

Built with **Qt 6 / QML**, driving the OBSBOT SDK. Runs on **KDE and GNOME** (Wayland via XWayland, or X11). No vendor bloat, no telemetry — and deliberately **honest**: every control maps to a real SDK call, and anything the camera doesn't actually support is shown disabled with the reason rather than faked.

![Live Control](docs/images/control.png)

---

## What it does

There's no official OBSBOT control app for Linux. This fills that gap with a compact console that talks to the camera over USB through the OBSBOT SDK:

- **Live status** — product, serial, firmware, mode, run state, zoom, AI mode, video fps, and the selected preview resolution.
- **PTZ control** — a **draggable joystick** for continuous hold-to-move (with proper safety stops: stop on release / window-blur / SDK error / dead-man timeout) *plus* precise **arrow nudges** (one bounded step per tap). Configurable step (2° / 5° / 10°) and speed.
- **Zoom & FOV** — 1.0–2.0× zoom, and Wide / Medium / Narrow field of view.
- **Wake / Sleep / Center**, and optional **sleep-on-exit**.
- **AI tracking** — AI Track (the camera follows a person and keeps their face framed; the ring LED turns blue), Face autofocus, and Gesture control.
- **Image tuning** — Brightness / Contrast / Saturation / Sharpness (0–100) with one-click reset.
- **Presets** — three saved pan/tilt/zoom/FOV positions with save / recall / overwrite / clear, **load-a-preset on startup or wake**, and **return-to-a-preset after AI is turned off**.
- **Embedded live preview** — the camera's real video stream right in the app window, at a selectable resolution (1080p30 / 1080p60 / 720p60 / 4K30), with an external `ffplay` window kept as a fallback. No fake/placeholder video is ever shown.
- **Activity log** — every command and its real SDK return code, so you always know what the camera actually did.

Settings and presets persist to `~/.config/obsbot4linux/obsbot4linux.json` (`$XDG_CONFIG_HOME` instead of `~/.config` when it is set to an absolute path).

## Screenshots

| Image & Exposure | AI Tracking | Presets |
|---|---|---|
| ![Image](docs/images/image.png) | ![Tracking](docs/images/tracking.png) | ![Presets](docs/images/presets.png) |

## Honest by default

Where the camera / SDK genuinely supports a feature, it's wired to a real call and its result is logged. Where support is unverified or absent, the control is **shown disabled with a clear reason** instead of pretending to work. For example, on the Tiny 3 the SDK does not expose HDR, white balance, exposure, or advanced tracking parameters — so those are labeled as such, not faked. No placeholder video, no invented status values.

## Quick start

**Prebuilt AppImage** (easiest — 64-bit Linux with glibc 2.39+):

```sh
chmod +x OBSBOT4Linux-x86_64.AppImage
./OBSBOT4Linux-x86_64.AppImage
```

**Since v0.3.2** the AppImage starts on Ubuntu 24.04 (tested on 24.04.5) and
is built for any system with glibc 2.39 or newer, such as Linux Mint 22 (not
yet confirmed there). v0.3.1 did not start on Ubuntu 24.04: a library it bundled needed glibc
2.43 (#15). The AppImage now uses your system's GLib and PulseAudio client
libraries, which desktop installs normally include. If one of the libraries it
checks is missing or too old, it says so before starting, for example naming
the package that provides `libpulse.so.0`. It mounts itself with the FUSE helper
`fusermount3` (package `fuse3`) or `fusermount`, which desktops normally have; the old `libfuse2`
is not needed. Details, and how to run it without FUSE:
[docs/INSTALL.md](docs/INSTALL.md#2-prebuilt-appimage-easiest).

> **⚠️ Note on the AppImage & the OBSBOT SDK.** For "download-and-run" convenience,
> the prebuilt AppImage is self-contained and **bundles OBSBOT's proprietary
> `libdev.so` SDK** so it works out of the box. That SDK is OBSBOT's property — it
> is **not** part of this project's source and is excluded from this repository;
> it is included **only** inside the convenience AppImage. If you are OBSBOT, or
> otherwise object to the SDK being distributed this way, please **contact me at
> vampyren@protonmail.com** and I will remove the bundled build promptly. Building
> from source (below) never redistributes the SDK — you supply it yourself.

**Build from source** (Arch / CachyOS example):

```sh
sudo pacman -S --needed cmake qt6-base qt6-declarative qt6-multimedia qt6-wayland
# place the January 2026 OBSBOT SDK in sdk/old/libdev_v2.1.0_8/ (see docs/INSTALL.md), then:
./obsbot4linux      # configures, builds, and runs
```

No root, no global install, no sudo for the camera — USB discovery works unprivileged (you just need to be in the `video` group, which is normal).

👉 **Full setup, the SDK requirement, dependencies and troubleshooting: [docs/INSTALL.md](docs/INSTALL.md).**
Architecture and design language: [docs/DESIGN.md](docs/DESIGN.md).

## The OBSBOT SDK (important)

This app links OBSBOT's proprietary **`libdev`** SDK, which is **not included** in this repository (it's OBSBOT's, not ours to redistribute). You supply it yourself and place it under `sdk/` — see [docs/INSTALL.md](docs/INSTALL.md). Everything in this repo is the control application; the camera SDK stays under OBSBOT's own license.

The releases use OBSBOT's **January 2026** SDK build (`libdev.so.1.0.3`), and a build from source uses it by default from `sdk/old/libdev_v2.1.0_8/`. OBSBOT later re-released the SDK under the same `libdev_v2.1.0_8` name with a different library (May 2026), which this project has not adopted; a source build can still select it explicitly, with a warning (see [docs/INSTALL.md](docs/INSTALL.md#1-the-obsbot-sdk-required-not-included)).

## Status

**v0.3.3** — Verified on CachyOS KDE Plasma with an OBSBOT Tiny 3 (firmware 6.6.9.1). The published AppImage launched, detected the camera, and woke it from sleep. Both built-in preview modes showed live video when selected, and the camera responded to movement controls. v0.3.3 corrects outdated references to the settings file location. Pre-1.0 while features are still being added. New in 0.3.2: the AppImage starts on Ubuntu 24.04 (it now uses the system's GLib and PulseAudio client library) and checks for missing or too-old system libraries before starting (#15). Development notes live in [docs/dev/](docs/dev/); planned work is tracked on the [project board](https://github.com/users/vampyren/projects/4).

## Platform & compatibility

- Linux, x86-64, glibc 2.39 or newer for the AppImage, with the C++ runtime and GLib of that generation (Ubuntu 24.04 baseline: GCC 14 `libstdc++`, GLib 2.80) — built for Arch/CachyOS, Ubuntu 24.04+, Mint 22+, Debian 13+, Fedora 40+. The v0.3.2 and v0.3.3 AppImages were tested on Ubuntu 24.04.5 and on an Ubuntu 26.04 GNOME desktop. v0.3.3 on CachyOS: Verified on CachyOS KDE Plasma with an OBSBOT Tiny 3 (firmware 6.6.9.1). The published AppImage launched, detected the camera, and woke it from sleep. Both built-in preview modes showed live video when selected, and the camera responded to movement controls. Linux Mint 22.3 still awaits direct confirmation.
- KDE Plasma and GNOME (and other desktops); the AppImage runs under Wayland via XWayland, or natively on X11 (a source build can also run natively on Wayland).
- **Cameras:** OBSBOT Tiny 3 today. The architecture is model-agnostic (the SDK exposes a shared `Device` API), so support for other OBSBOT models can be added as they're tested.
- The GTK proof-of-concept it grew from is kept under `gui/` for reference.

## Contributing

Issues and PRs welcome — especially reports/testing on other OBSBOT models. Because the SDK isn't in the repo, you'll need to obtain it and place it under `sdk/` first (see [docs/INSTALL.md](docs/INSTALL.md)).

## License

The application code is licensed under the **European Union Public Licence v1.2 (EUPL-1.2)** — see [LICENSE](LICENSE). This covers this project's own code only; the OBSBOT SDK (linked at build/run time, not distributed here) remains under OBSBOT's own terms.
