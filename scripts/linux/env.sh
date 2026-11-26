#!/usr/bin/env bash
# Shared environment for Linux builds: VCPKG_ROOT and the repo-local Python 3.14 the build uses.
# Source it: . scripts/linux/env.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg-lila}"
export LILA_PYTHON_DIR="${LILA_PYTHON_DIR:-$("$ROOT/scripts/fetch-python.sh")}"
export PATH="$HOME/.local/bin:$LILA_PYTHON_DIR/bin:$PATH"
# CC/CXX are left alone: cmake/toolchains/linux-gcc.cmake picks the newest gcc-toolset on Enterprise Linux when the
# system compiler is older than GCC 13 (C++20 <format>). Set CC/CXX before sourcing this to override it.
