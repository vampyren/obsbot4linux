#!/usr/bin/env bash
# Build OBSBOT4Linux inside an isolated Ubuntu 24.04 (GLIBC 2.39 target) container.
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$SCRIPT_DIR"

MODE="test"
VERBOSE=false

for arg in "$@"; do
    case "$arg" in
        --stable|--release)
            MODE="stable"
            ;;
        --test)
            MODE="test"
            ;;
        --verbose|-v)
            VERBOSE=true
            ;;
        --help|-h)
            echo "Usage: $0 [--test (default) | --stable] [--verbose]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg"
            echo "Usage: $0 [--test (default) | --stable] [--verbose]"
            exit 1
            ;;
    esac
done

echo ">> Mode: $MODE (use --stable for release builds)"
echo ">> Ensuring docker builder image is up to date..."
if [ "$VERBOSE" = "true" ]; then
    docker build -t obsbot4linux-builder -f Dockerfile.build .
else
    docker build -q -t obsbot4linux-builder -f Dockerfile.build . >/dev/null
fi

echo ">> Running AppImage build ($MODE) inside container..."
LOG_FILE="/tmp/obsbot4linux-build-${MODE}.log"

BUILD_CMD="docker run --rm -u $(id -u):$(id -g) -e OBSBOT_ALLOW_UNPINNED_SDK=1 -e OBSBOT_SKIP_FLOOR_CHECK=1 -v \"$SCRIPT_DIR\":/workspace obsbot4linux-builder /workspace/qt/packaging/build-appimage.sh $MODE"

if [ "$VERBOSE" = "true" ]; then
    eval "$BUILD_CMD"
else
    if eval "$BUILD_CMD" > "$LOG_FILE" 2>&1; then
        echo ">> AppImage build succeeded!"
        tail -n 6 "$LOG_FILE"
    else
        echo ">> Build FAILED! Last 30 lines of output:"
        tail -n 30 "$LOG_FILE"
        exit 1
    fi
fi

if [ "$MODE" = "stable" ]; then
    echo ">> Stable artifact ready at: dist/stable/OBSBOT4Linux-x86_64.AppImage"
else
    echo ">> Test artifact ready at:   dist/test/OBSBOT4Linux-test.AppImage"
    echo ">> To promote this test build to stable, run: ./promote-to-stable.sh"
fi
