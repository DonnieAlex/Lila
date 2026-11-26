#!/usr/bin/env bash
# Configures if needed, then builds every target. Usage: ./build.sh [build dir] [config], defaults build Release.
# Qt comes from vcpkg and Python 3.14 from scripts/fetch-python.sh, never from the distro: run scripts/linux/deps.sh
# once first for the distro packages, then this. Packaging (tarball and RPM): scripts/linux/package.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIR="${1:-build}"
CONFIG="${2:-Release}"

# Finds the repo-local Python 3.14 and defaults VCPKG_ROOT to ~/vcpkg-lila.
if [ -z "${VCPKG_ROOT:-}" ] || [ -z "${LILA_PYTHON_DIR:-}" ]; then
    . "$ROOT/scripts/linux/env.sh"
fi
if [ ! -x "$VCPKG_ROOT/vcpkg" ]; then
    echo "[failed] VCPKG_ROOT=$VCPKG_ROOT has no vcpkg. Clone github.com/microsoft/vcpkg there and run its bootstrap-vcpkg.sh, or set VCPKG_ROOT." >&2
    exit 1
fi

if [ ! -f "$ROOT/$DIR/build.ninja" ]; then
    # The USD port only knows a Windows Python layout.
    cmake --preset linux -S "$ROOT" -B "$ROOT/$DIR" -DLILA_USD=OFF
fi
cmake --build "$ROOT/$DIR" --config "$CONFIG"
