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
#   qt/packaging/build-appimage.sh
#   OBSBOT_SDK_ROOT=/path/to/libdev_v2.1.0_8 qt/packaging/build-appimage.sh
#
# Qt discovery: uses `qmake`/`qmake6` from PATH by default. To build against a
# non-PATH Qt (e.g. the sandbox aqt install), set QMAKE and CMAKE_PREFIX_PATH:
#   QMAKE=/path/to/Qt/6.x/gcc_64/bin/qmake \
#   CMAKE_PREFIX_PATH=/path/to/Qt/6.x/gcc_64 qt/packaging/build-appimage.sh
set -euo pipefail

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)   # qt/packaging
QT_DIR=$(cd -- "$HERE/.." && pwd)                   # qt/
REPO=$(cd -- "$QT_DIR/.." && pwd)                   # repo root
# OBSBOT SDK drop to build against. Default: the repo-local sdk/libdev_v2.1.0_8.
# Override to pick another drop, e.g. the January build kept in sdk/old/:
#   OBSBOT_SDK_ROOT="$PWD/sdk/old/libdev_v2.1.0_8" qt/packaging/build-appimage.sh
SDK_ROOT=$(cd -- "${OBSBOT_SDK_ROOT:-$REPO/sdk/libdev_v2.1.0_8}" && pwd)
SDK_LIB="$SDK_ROOT/linux/x86_64-release"

BUILD="$QT_DIR/build-appimage"
APPDIR="$QT_DIR/AppDir"
TOOLS="$HERE/tools"
DIST="$REPO/dist"
OUT="$DIST/OBSBOT4Linux-x86_64.AppImage"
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
export LD_LIBRARY_PATH="$QT_LIB_DIR:$SDK_LIB:${LD_LIBRARY_PATH:-}"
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

# --- bundle the OBSBOT SDK (.so + SONAME symlink) ---------------------------
mkdir -p "$APPDIR/usr/lib"
# Bundle exactly the SDK library the binary links (its DT_NEEDED soname), never a
# hard-coded file name: an SDK drop can ship several libdev builds side by side.
SDK_SONAME=$(readelf -dW "$APPDIR/usr/bin/obsbot4linux" | sed -n 's/.*NEEDED.*\[\(libdev\.so[^]]*\)\].*/\1/p')
[ -n "$SDK_SONAME" ] && [ -f "$SDK_LIB/$SDK_SONAME" ] ||
    { echo "error: binary's SDK soname '${SDK_SONAME:-none}' not found in $SDK_LIB" >&2; exit 1; }
echo ">> SDK library: $SDK_SONAME"
cp -av "$SDK_LIB/$SDK_SONAME" "$APPDIR/usr/lib/"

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

# System-service client libraries come from the HOST (issue #15). Copies taken
# from the build machine pin the whole AppImage to that machine's glibc (v0.3.1:
# GLib needed GLIBC_2.43 via free_sized; a later host update did the same to
# libmp3lame, pulled in by the PulseAudio client). Both keep a stable ABI and are
# on every desktop, and the PulseAudio client should match the user's own sound
# server anyway — the same reasoning as the GPU stack pruned above.
#   GLib family:      needed by Qt Core/Gui (event loop) and the network plugin.
#   PulseAudio client: libpulse.so.0 is linked by Qt Multimedia; libpulsecommon
#                     is its private, version-locked half and must go with it.
echo ">> using host GLib + PulseAudio client: removing the bundled copies"
for lib in libglib-2.0.so.0 libgio-2.0.so.0 libgobject-2.0.so.0 \
           libgmodule-2.0.so.0 libgthread-2.0.so.0 \
           libpulse.so.0 libpulse-simple.so.0 'libpulsecommon-*.so'; do
    for f in "$APPDIR"/usr/lib/$lib; do
        if [ -e "$f" ]; then rm -f "$f"; echo "   removed ${f##*/}"; fi
    done
done

# Then drop what only those libraries pulled in — each only once no remaining
# bundled ELF lists it as NEEDED, repeated until nothing changes (the chains are
# several deep: libpulsecommon -> libsndfile -> libFLAC -> libogg, ...).
needed_by_bundle() { # soname -> true if any bundled ELF lists it as NEEDED
    local deps   # captured first: `grep -q` in a pipe trips pipefail via SIGPIPE
    deps=$(find "$APPDIR/usr" -type f \( -name '*.so*' -o -path "$APPDIR/usr/bin/*" \) -print0 |
           xargs -0 -r readelf -dW 2>/dev/null || true)
    grep -Fq "Shared library: [$1]" <<< "$deps"
}
ORPHAN_CANDIDATES="libffi.so.8 libmount.so.1 libblkid.so.1 libselinux.so.1 libpcre2-8.so.0
    libsndfile.so.1 libFLAC.so.14 libvorbis.so.0 libvorbisenc.so.2 libogg.so.0 libopus.so.0
    libmpg123.so.0 libmp3lame.so.0 libasyncns.so.0 libapparmor.so.1"
changed=1
while [ $changed -eq 1 ]; do
    changed=0
    for lib in $ORPHAN_CANDIDATES; do
        [ -e "$APPDIR/usr/lib/$lib" ] || continue
        if ! needed_by_bundle "$lib"; then
            rm -f "$APPDIR/usr/lib/$lib"
            echo "   removed orphan $lib"
            changed=1
        fi
    done
done
for lib in $ORPHAN_CANDIDATES; do
    if [ -e "$APPDIR/usr/lib/$lib" ]; then echo "   keeping $lib (still needed by another bundled library)"; fi
done

# Exactly one OBSBOT SDK library may ship, and it must be the one the binary links.
SDK_FILES=$(find "$APPDIR/usr/lib" -maxdepth 1 -name 'libdev.so*' -printf '%f\n' | sort)
if [ "$SDK_FILES" != "$SDK_SONAME" ]; then
    echo "error: bundled SDK files [$(echo $SDK_FILES)] != linked soname [$SDK_SONAME]" >&2
    exit 1
fi

# --- glibc ceiling: oldest host glibc this AppImage supports ------------------
# Every bundled ELF must run on glibc $GLIBC_CEILING (Ubuntu 24.04 / Mint 22).
# The build FAILS, naming each offending file and the version it needs, if any
# bundled file requires newer. Raise this only as a deliberate support decision.
GLIBC_CEILING=2.39
GLIBC_REQUIRED=$("$HERE/check-glibc-ceiling.sh" "$APPDIR" "$GLIBC_CEILING" --print-max) ||
    { echo "error: bundled payload exceeds the glibc $GLIBC_CEILING ceiling (see above) — build stopped" >&2; exit 1; }

# --- AppRun: offline compatibility pre-check, then exec the app --------------
# Replaces linuxdeploy's AppRun symlink. Platform steering (force xcb under a
# Wayland session) stays inside the binary — see main.cpp.
rm -f "$APPDIR/AppRun"
sed "s/@GLIBC_REQUIRED@/$GLIBC_REQUIRED/" "$HERE/AppRun" > "$APPDIR/AppRun"
chmod 755 "$APPDIR/AppRun"
grep -q "^GLIBC_REQUIRED='$GLIBC_REQUIRED'\$" "$APPDIR/AppRun" ||
    { echo "error: AppRun glibc requirement was not embedded" >&2; exit 1; }
echo ">> AppRun installed (requires glibc >= $GLIBC_REQUIRED)"

# --- build the AppImage from the pruned AppDir ------------------------------
rm -f "$OUT"
ARCH=x86_64 "$TOOLS/appimagetool" "$APPDIR" "$OUT"
chmod +x "$OUT"
echo ">> done: $OUT"
