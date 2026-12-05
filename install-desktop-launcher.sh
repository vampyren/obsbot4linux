#!/usr/bin/env bash
# install-desktop-launcher.sh
# Installs desktop launcher and terminal shortcut 'locc' for Linux OBSBOT Control Center.
# Also installs 'locc-test' if a test build exists in dist/test/.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STABLE_APPIMAGE="${SCRIPT_DIR}/dist/stable/OBSBOT4Linux-x86_64.AppImage"
FALLBACK_APPIMAGE="${SCRIPT_DIR}/dist/OBSBOT4Linux-x86_64.AppImage"
TEST_APPIMAGE="${SCRIPT_DIR}/dist/test/OBSBOT4Linux-test.AppImage"
ICON_SRC="${SCRIPT_DIR}/qt/packaging/icons/obsbot4linux-256.png"

APPS_DIR="${HOME}/.local/share/applications"
ICONS_DIR="${HOME}/.local/share/icons/hicolor/256x256/apps"
BIN_DIR="${HOME}/.local/bin"

mkdir -p "${APPS_DIR}"
mkdir -p "${ICONS_DIR}"
mkdir -p "${BIN_DIR}"

if [[ -f "${ICON_SRC}" ]]; then
    cp -f "${ICON_SRC}" "${ICONS_DIR}/obsbot4linux.png"
    cp -f "${ICON_SRC}" "${ICONS_DIR}/locc.png"
    echo "✔ Icon installed to ${ICONS_DIR}/locc.png"
fi

# Pick stable AppImage (or fallback to top-level if stable hasn't been built yet)
APPIMAGE_PATH="${STABLE_APPIMAGE}"
if [[ ! -f "${APPIMAGE_PATH}" && -f "${FALLBACK_APPIMAGE}" ]]; then
    APPIMAGE_PATH="${FALLBACK_APPIMAGE}"
fi

# Ensure AppImage is executable
if [[ -f "${APPIMAGE_PATH}" ]]; then
    chmod +x "${APPIMAGE_PATH}"
fi

# Create main stable desktop entry
DESKTOP_FILE="${APPS_DIR}/locc.desktop"
cat > "${DESKTOP_FILE}" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Linux OBSBOT Control Center (locc)
GenericName=OBSBOT Camera Control
Comment=Linux Control Center for OBSBOT cameras
Exec=${APPIMAGE_PATH}
Icon=locc
Terminal=false
Categories=AudioVideo;Video;Utility;
Keywords=obsbot;locc;webcam;ptz;camera;gimbal;
StartupWMClass=obsbot4linux
EOF

chmod +x "${DESKTOP_FILE}"
echo "✔ Desktop entry created: ${DESKTOP_FILE}"

# Create terminal CLI shortcut: ~/.local/bin/locc
ln -sf "${APPIMAGE_PATH}" "${BIN_DIR}/locc"
echo "✔ CLI shortcut created: ${BIN_DIR}/locc"

# If a test AppImage exists, install companion test desktop entry & test CLI shortcut
if [[ -f "${TEST_APPIMAGE}" ]]; then
    chmod +x "${TEST_APPIMAGE}"
    TEST_DESKTOP_FILE="${APPS_DIR}/locc-test.desktop"
    cat > "${TEST_DESKTOP_FILE}" <<EOF
[Desktop Entry]
Type=Application
Version=1.0
Name=Linux OBSBOT Control Center (Test Build)
GenericName=OBSBOT Camera Control (Test)
Comment=Test/Development Build of OBSBOT Control Center
Exec=${TEST_APPIMAGE}
Icon=locc
Terminal=false
Categories=AudioVideo;Video;Utility;
Keywords=obsbot;locc;test;webcam;ptz;camera;gimbal;
StartupWMClass=obsbot4linux
EOF
    chmod +x "${TEST_DESKTOP_FILE}"
    ln -sf "${TEST_APPIMAGE}" "${BIN_DIR}/locc-test"
    echo "✔ Test Desktop entry created: ${TEST_DESKTOP_FILE}"
    echo "✔ Test CLI shortcut created: ${BIN_DIR}/locc-test"
fi

# Update desktop database if tool exists
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "${APPS_DIR}" || true
fi

echo ""
echo "Installation complete!"
echo "  - Stable Desktop entry: 'Linux OBSBOT Control Center (locc)' -> ${APPIMAGE_PATH}"
echo "  - Terminal command: locc"
if [[ -f "${TEST_APPIMAGE}" ]]; then
    echo "  - Test Desktop entry:   'Linux OBSBOT Control Center (Test Build)' -> ${TEST_APPIMAGE}"
    echo "  - Test Terminal command: locc-test"
fi
