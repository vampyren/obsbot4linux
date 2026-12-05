#!/usr/bin/env bash
# Promote the tested AppImage to the stable daily-driver build.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$SCRIPT_DIR"

TEST_APPIMAGE="$SCRIPT_DIR/dist/test/OBSBOT4Linux-test.AppImage"
STABLE_DIR="$SCRIPT_DIR/dist/stable"
STABLE_APPIMAGE="$STABLE_DIR/OBSBOT4Linux-x86_64.AppImage"

if [ ! -f "$TEST_APPIMAGE" ]; then
    echo "Error: No test build found at $TEST_APPIMAGE" >&2
    echo "Run ./build-in-docker.sh first." >&2
    exit 1
fi

mkdir -p "$STABLE_DIR"

# Resolve symlink to get actual file
REAL_TEST_TARGET=$(readlink -f "$TEST_APPIMAGE")

echo "Promoting $REAL_TEST_TARGET to stable..."
cp -pf "$REAL_TEST_TARGET" "$STABLE_APPIMAGE"
chmod +x "$STABLE_APPIMAGE"

# Update top-level convenience symlink
ln -sf "stable/OBSBOT4Linux-x86_64.AppImage" "$SCRIPT_DIR/dist/OBSBOT4Linux-x86_64.AppImage"

echo "✔ Promoted to stable: $STABLE_APPIMAGE"
echo "  Run ./install-desktop-launcher.sh if you haven't updated your desktop shortcuts."
