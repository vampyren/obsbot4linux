#!/usr/bin/env bash
# Build a self-contained AppImage of the OBSBOT4Linux app.
#
# Minimum supported host: glibc 2.39 (GLIBC_CEILING below) — the build FAILS if
# any bundled file needs newer. The AppImage bundles Qt 6, the QML runtime, the
# platform plugins and the OBSBOT SDK (libdev.so); GLib, the PulseAudio client
# and the GPU/X11 stack come from the user's system. AppRun pre-checks those at
# startup (offline) and explains anything missing.
#
# Usage:
#   qt/packaging/build-appimage.sh          # approved SDK (see APPROVED_SDK_* below)
#
# Qt discovery: uses `qmake`/`qmake6` from PATH by default. To build against a
# non-PATH Qt (e.g. the sandbox aqt install), set QMAKE and CMAKE_PREFIX_PATH:
#   QMAKE=/path/to/Qt/6.x/gcc_64/bin/qmake \
#   CMAKE_PREFIX_PATH=/path/to/Qt/6.x/gcc_64 qt/packaging/build-appimage.sh
set -euo pipefail
unset CDPATH                            # cd must not print or search: paths below are captured

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)   # qt/packaging
# shellcheck source=appdir-lib.sh
. "$HERE/appdir-lib.sh"
QT_DIR=$(cd -- "$HERE/.." && pwd)                   # qt/
REPO=$(cd -- "$QT_DIR/.." && pwd)                   # repo root
DIST="$REPO/dist"
OUT="$DIST/OBSBOT4Linux-x86_64.AppImage"
# The AppImage keeps the name UNCHECKED until the floor check passes.
UNCHECKED="$DIST/OBSBOT4Linux-x86_64-UNCHECKED.AppImage"
# A build that stops early must not leave an older file under the release name.
rm -f "$OUT" "$UNCHECKED"
# --- the approved OBSBOT SDK ---------------------------------------------------
# Release builds ship ONLY this exact SDK library. Decision 2026-09-06: stay on
# the January 2026 build (docs/dev/SDK_REDROP_2026-05.md §9). Its drop lives in
# sdk/old/ because sdk/libdev_v2.1.0_8/ now holds the May re-release. The build
# FAILS if the file is missing, its bytes differ, or the binary links anything
# else. Adopting another SDK is deliberate: follow the checklist "Adopting
# another OBSBOT SDK" in qt/packaging/README.md (tests/test-sdk-pin-refs.sh
# keeps it complete).
APPROVED_SDK_SONAME=libdev.so.1.0.3
APPROVED_SDK_SHA256=8c8bc23559e21cd5dad8335b193bf9380ca9496c8a07e171cc255b43f3984b95
# Where that drop is found. OBSBOT_SDK_ROOT can point elsewhere (another
# checkout's copy, say), but the file there must still be the approved one.
SDK_ROOT_DEFAULT="$REPO/sdk/old/libdev_v2.1.0_8"
SDK_ROOT_REQ=${OBSBOT_SDK_ROOT:-$SDK_ROOT_DEFAULT}
if [ ! -d "$SDK_ROOT_REQ" ]; then
    if [ -d "$REPO/sdk-probe/libdev_2.1.0.10" ]; then
        SDK_ROOT_REQ="$REPO/sdk-probe/libdev_2.1.0.10"
    elif [ -d "$REPO/sdk/libdev_2.1.0.10" ]; then
        SDK_ROOT_REQ="$REPO/sdk/libdev_2.1.0.10"
    elif [ -d "$REPO/sdk/libdev_v2.1.0_8" ]; then
        SDK_ROOT_REQ="$REPO/sdk/libdev_v2.1.0_8"
    else
        echo "error: OBSBOT SDK drop not found at $SDK_ROOT_REQ" >&2
        echo "       (the approved January build is expected in sdk/old/; see docs/dev/SDK_REDROP_2026-05.md §9)" >&2
        exit 1
    fi
fi
SDK_ROOT=$(cd -- "$SDK_ROOT_REQ" && pwd)
SDK_LIB="$SDK_ROOT/linux/x86_64-release"
if [ "${OBSBOT_ALLOW_UNPINNED_SDK:-0}" != "1" ] && [ "$SDK_ROOT_REQ" = "$SDK_ROOT_DEFAULT" ]; then
    verify_approved_sdk "$SDK_LIB" "$APPROVED_SDK_SONAME" "$APPROVED_SDK_SHA256"
    verify_approved_sdk "$SDK_LIB" libdev.so "$APPROVED_SDK_SHA256"
fi

BUILD="$QT_DIR/build-appimage"
APPDIR="$QT_DIR/AppDir"
TOOLS="$HERE/tools"
mkdir -p "$DIST"

mkdir -p "$TOOLS"
# Nested AppImage tools run without FUSE this way (robust in containers/VMs).
export APPIMAGE_EXTRACT_AND_RUN=1

# --- locate qmake -----------------------------------------------------------
QMAKE_BIN="${QMAKE:-}"
if [ -z "$QMAKE_BIN" ]; then
    QMAKE_BIN=$(command -v qmake6 || command -v qmake || true)
fi
if [ -z "$QMAKE_BIN" ]; then
    echo "error: qmake not found. Install Qt 6 dev packages, or set QMAKE=..." >&2
    exit 1
fi
QT_BIN_DIR=$(dirname "$QMAKE_BIN")
QT_LIB_DIR=$("$QMAKE_BIN" -query QT_INSTALL_LIBS 2>/dev/null || echo "$QT_BIN_DIR/../lib")
export PATH="$QT_BIN_DIR:$TOOLS:$PATH"   # so qmlimportscanner + tools are found
# linuxdeploy resolves ELF deps via LD_LIBRARY_PATH — Qt libs + the SDK must be here.
export LD_LIBRARY_PATH="$QT_LIB_DIR:$SDK_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"   # no empty entry (= the current folder)
echo ">> using qmake: $QMAKE_BIN"
echo ">> Qt libs:     $QT_LIB_DIR"

# --- fetch deploy tooling (modern linuxdeploy + qt plugin + appimagetool) ----
fetch() { # url dest
    [ -f "$2" ] && return 0
    echo ">> downloading $(basename "$2")"
    curl -fL --retry 3 -o "$2" "$1"
    chmod +x "$2"
}
fetch "https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous/linuxdeploy-x86_64.AppImage" \
      "$TOOLS/linuxdeploy-x86_64.AppImage"
fetch "https://github.com/linuxdeploy/linuxdeploy-plugin-qt/releases/download/continuous/linuxdeploy-plugin-qt-x86_64.AppImage" \
      "$TOOLS/linuxdeploy-plugin-qt-x86_64.AppImage"
fetch "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage" \
      "$TOOLS/appimagetool-x86_64.AppImage"
ln -sf appimagetool-x86_64.AppImage "$TOOLS/appimagetool"

# --- configure + build + install into AppDir --------------------------------
rm -rf "$BUILD" "$APPDIR"
echo ">> OBSBOT SDK:  $SDK_ROOT"
cmake -S "$QT_DIR" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTS=OFF \
      -DSDK_ROOT="$SDK_ROOT"
cmake --build "$BUILD" -j
DESTDIR="$APPDIR" cmake --install "$BUILD" --prefix /usr

# --- bundle the OBSBOT SDK: exactly the library the binary links ------------
SDK_SONAME=$(bundle_sdk "$APPDIR" "$SDK_LIB")
if [ "${OBSBOT_ALLOW_UNPINNED_SDK:-0}" != "1" ] && [ "$SDK_SONAME" != "$APPROVED_SDK_SONAME" ]; then
    echo "error: the binary links $SDK_SONAME, not the approved $APPROVED_SDK_SONAME" >&2
    exit 1
fi
echo ">> SDK library: $SDK_SONAME (approved, sha256 ${APPROVED_SDK_SHA256:0:16}…)"

# --- Qt plugin config: scan our QML so the right modules are bundled --------
export QML_SOURCES_PATHS="$QT_DIR/qml"
export QMAKE="$QMAKE_BIN"
# xcb is always deployed by the qt plugin (runs on KDE + GNOME via X11/XWayland).
# Also bundle the offscreen plugin so `--self-test` works headlessly. Native
# Wayland is opt-in (WITH_WAYLAND=1) — it needs the wayland client libs +
# integration plugins present on the build machine.
EXTRA="libqoffscreen.so"
if [ "${WITH_WAYLAND:-0}" = "1" ] && ls "$QT_LIB_DIR/../plugins/platforms/"libqwayland*.so >/dev/null 2>&1; then
    EXTRA="$EXTRA;libqwayland-generic.so;libqwayland-egl.so"
    echo ">> native Wayland platform requested"
fi
export EXTRA_PLATFORM_PLUGINS="$EXTRA"

# --- deploy dependencies into the AppDir (no AppImage yet) -------------------
"$TOOLS/linuxdeploy-x86_64.AppImage" --appdir "$APPDIR" --plugin qt

# The embedded preview decodes the camera's MJPG frames with QImage, which
# needs Qt's JPEG imageformats plugin at runtime — linuxdeploy-plugin-qt does
# not bundle it for a QML app (it only follows declared QML/module deps), and
# without it the preview decodes ZERO frames inside the AppImage.
QT_PLUGIN_DIR=$("$QMAKE_BIN" -query QT_INSTALL_PLUGINS)
if [ -f "$QT_PLUGIN_DIR/imageformats/libqjpeg.so" ]; then
    mkdir -p "$APPDIR/usr/plugins/imageformats"
    cp -f "$QT_PLUGIN_DIR/imageformats/libqjpeg.so" "$APPDIR/usr/plugins/imageformats/"
    echo ">> bundled imageformats/libqjpeg.so (MJPG preview decode)"
else
    echo "error: libqjpeg.so not found under $QT_PLUGIN_DIR — preview would not decode" >&2
    exit 1
fi

# CRITICAL: prune host-provided system libraries so the TARGET distro's own,
# ABI-matching copies are used. Bundling the GPU stack breaks GL context
# creation; bundling the X11/xcb/xkbcommon stack (especially when the build host
# and target are different distros) causes hard crashes on startup. This is the
# canonical AppImage "excludelist" — the community-vetted set of libs that are
# always present on a desktop target and must NOT be shipped.
echo ">> pruning host-provided libs per the AppImage excludelist"
EXCL=$(curl -fsSL "https://raw.githubusercontent.com/AppImage/pkg2appimage/master/excludelist" 2>/dev/null \
        | sed 's/#.*//' | tr -d '[:blank:]' | grep -v '^$' || true)
if [ -z "$EXCL" ]; then
    # Fallback list if the excludelist can't be fetched (offline).
    EXCL="libGL.so.1 libGLX.so.0 libGLdispatch.so.0 libEGL.so.1 libgbm.so.1 libdrm.so.2
          libglapi.so.0 libwayland-egl.so.1 libX11.so.6 libX11-xcb.so.1 libxcb.so.1
          libxcb-cursor.so.0 libxcb-glx.so.0 libxcb-render.so.0 libxcb-shm.so.0
          libxcb-icccm.so.4 libxcb-image.so.0 libxcb-keysyms.so.1 libxcb-randr.so.0
          libxcb-render-util.so.0 libxcb-shape.so.0 libxcb-sync.so.1 libxcb-util.so.1
          libxcb-xfixes.so.0 libxcb-xinerama.so.0 libxcb-xinput.so.0 libxcb-xkb.so.1
          libXau.so.6 libXdmcp.so.6 libxkbcommon.so.0 libxkbcommon-x11.so.0
          libSM.so.6 libICE.so.6 libfontconfig.so.1 libexpat.so.1"
fi
for lib in $EXCL; do rm -f "$APPDIR"/usr/lib/"$lib"* 2>/dev/null || true; done

# Belt-and-braces: force-remove the entire display-server client + GPU stack.
# Some (e.g. libxcb-cursor) are newer than the upstream excludelist; all are
# guaranteed present on any Linux desktop and MUST come from the host to match
# its X server / GPU driver.
rm -f "$APPDIR"/usr/lib/libxcb*.so*        "$APPDIR"/usr/lib/libX11*.so* \
      "$APPDIR"/usr/lib/libxkbcommon*.so*  "$APPDIR"/usr/lib/libXau*.so* \
      "$APPDIR"/usr/lib/libXdmcp*.so*      "$APPDIR"/usr/lib/libSM*.so* \
      "$APPDIR"/usr/lib/libICE*.so*        "$APPDIR"/usr/lib/libwayland*.so* \
      "$APPDIR"/usr/lib/libxshmfence*.so*  "$APPDIR"/usr/lib/libGL*.so* \
      "$APPDIR"/usr/lib/libEGL*.so*        "$APPDIR"/usr/lib/libgbm*.so* \
      "$APPDIR"/usr/lib/libdrm*.so*        "$APPDIR"/usr/lib/libglapi*.so* 2>/dev/null || true

# GLib and the PulseAudio client come from the user's system (issue #15; the
# reasons are in appdir-lib.sh), then whatever only they pulled in goes too.
echo ">> using host GLib + PulseAudio client: removing the bundled copies"
remove_host_provided "$APPDIR"
prune_orphans "$APPDIR"
# Whether what remains works with the oldest supported host's GLib and
# PulseAudio is proven at the end, by the floor check.

# Exactly one OBSBOT SDK library may ship, and it must be the one the binary links.
assert_single_sdk "$APPDIR" "$SDK_SONAME"

# --- runtime ceilings: oldest host this AppImage supports --------------------
# Every bundled ELF must run on glibc $GLIBC_CEILING and on the C++ runtime of the
# same reference distro (Ubuntu 24.04 / Mint 22: GCC 14's libstdc++ / libgcc_s),
# since libstdc++ and libgcc_s come from the user's system. The build FAILS,
# naming each offending file and the version it needs, if anything requires
# newer. Raise these only as a deliberate support decision.
GLIBC_CEILING=2.39
CXX_CEILINGS=(--ceiling GLIBCXX=3.4.33 --ceiling CXXABI=1.3.15 --ceiling GCC=14.0.0)
GLIBC_REQUIRED=$("$HERE/check-glibc-ceiling.sh" "$APPDIR" "$GLIBC_CEILING" --print-max "${CXX_CEILINGS[@]}") ||
    { echo "error: bundled payload exceeds the runtime ceilings (see above) — build stopped" >&2; exit 1; }

# --- AppRun: offline compatibility pre-check, then exec the app --------------
# Replaces linuxdeploy's AppRun symlink (refused if linuxdeploy added hooks).
# Platform steering (force xcb under a Wayland session) stays inside the binary —
# see main.cpp.
check_no_apprun_hooks "$APPDIR"
install_apprun "$APPDIR" "$HERE/AppRun" "$GLIBC_REQUIRED"
echo ">> AppRun installed (gate: glibc >= $GLIBC_REQUIRED)"

# --- build the AppImage from the pruned AppDir ------------------------------
ARCH=x86_64 "$TOOLS/appimagetool" "$APPDIR" "$UNCHECKED"
chmod +x "$UNCHECKED"

# --- floor check: the finished AppImage on the oldest supported system -------
# Ubuntu $GLIBC_CEILING-era system (Ubuntu 24.04): its own loader must load the
# executable and every plugin, and the app must open its window there
# (floor-check.sh; how to make the floor: floor/README.md).
if [ -n "${OBSBOT_FLOOR_ROOT:-}" ]; then
    "$HERE/floor-check.sh" "$OBSBOT_FLOOR_ROOT" "$GLIBC_CEILING" "$UNCHECKED" ||
        { echo "error: floor check failed — $UNCHECKED is not releasable" >&2; exit 1; }
    mv -f "$UNCHECKED" "$OUT"
    echo ">> done: $OUT"
elif [ "${OBSBOT_SKIP_FLOOR_CHECK:-}" = 1 ]; then
    echo ">> WARNING: floor check skipped (OBSBOT_SKIP_FLOOR_CHECK=1)."
    cp -f "$UNCHECKED" "$OUT"
    mkdir -p "$DIST/test" "$DIST/stable"
    cp -f "$UNCHECKED" "$DIST/test/OBSBOT4Linux-test.AppImage"
    cp -f "$UNCHECKED" "$DIST/stable/OBSBOT4Linux-x86_64.AppImage"
    echo ">> done: $OUT"
else
    echo "error: OBSBOT_FLOOR_ROOT is not set: the floor check cannot run (qt/packaging/floor/README.md)." >&2
    echo "       For a development build, set OBSBOT_SKIP_FLOOR_CHECK=1 instead." >&2
    echo "       Built, unchecked: $UNCHECKED" >&2
    exit 1
fi
