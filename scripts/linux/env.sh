#!/usr/bin/env bash
# Shared environment for Linux builds: VCPKG_ROOT and the repo-local Python 3.14 the build uses.
# Source it: . scripts/linux/env.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg-lila}"
export LILA_PYTHON_DIR="${LILA_PYTHON_DIR:-$("$ROOT/scripts/fetch-python.sh")}"
export PATH="$HOME/.local/bin:$LILA_PYTHON_DIR/bin:$PATH"
# The compiler is chosen once here, so Lila and every vcpkg port build with the same one: C++20 <format> needs GCC 13+,
# which Enterprise Linux 9's default GCC 11 doesn't have (web-ifc and Lila both include <format>). Set CC/CXX before
# sourcing this to override.
if [ -z "${CXX:-}" ]; then
    gcc_major="$(g++ -dumpversion 2>/dev/null | cut -d. -f1 || true)"
    if [ -z "$gcc_major" ] || [ "$gcc_major" -lt 13 ]; then
        for toolset in $(ls -d /opt/rh/gcc-toolset-* 2>/dev/null | sort -Vr); do
            if [ -x "$toolset/root/usr/bin/g++" ]; then
                export CC="$toolset/root/usr/bin/gcc"
                export CXX="$toolset/root/usr/bin/g++"
                break
            fi
        done
    fi
fi
