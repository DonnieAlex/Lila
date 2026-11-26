#!/usr/bin/env bash
# Distro packages Lila's Linux build needs on top of its vcpkg dependencies (which build from source) and the
# repo-local Python 3.14 (scripts/fetch-python.sh). Needs root; re-runs itself under sudo.
# Tested on AlmaLinux 10 and Rocky Linux 9. Usage: scripts/linux/deps.sh
set -euo pipefail
if [ "$(id -u)" -ne 0 ] && [ -z "${LILA_DEPS_ROOT:-}" ]; then
    exec sudo -E LILA_DEPS_ROOT=1 "$0" "$@"
fi

echo "Installing build dependencies"
if command -v dnf >/dev/null; then
    # gcc, autotools and nasm/yasm: vcpkg builds most ports from source, ffmpeg assembles with nasm.
    # libxcb-devel/xorg-x11-proto-devel: src/render links X11::xcb.  rpm-build + patchelf: scripts/linux/package.sh.
    pkgs="gcc gcc-c++ make ninja-build git curl zip unzip tar which pkgconf-pkg-config patchelf rpm-build
        autoconf autoconf-archive automake libtool bison flex gperf gettext gettext-devel patch
        perl-IPC-Cmd perl-ExtUtils-MakeMaker
        nasm yasm
        libxcb-devel xorg-x11-proto-devel libX11-devel libXau-devel libXdmcp-devel
        xcb-util-cursor-devel xcb-util-devel xcb-util-image-devel xcb-util-keysyms-devel
        xcb-util-renderutil-devel xcb-util-wm-devel libxkbcommon-devel libxkbcommon-x11-devel
        mesa-libGL-devel vulkan-loader-devel kernel-headers python3 python3-pip"
    # C++20 <format> needs GCC 13+, which Enterprise Linux 9's default GCC 11 doesn't have.
    gcc_major="$(g++ -dumpversion 2>/dev/null | cut -d. -f1)"
    if [ -z "$gcc_major" ] || [ "$gcc_major" -lt 13 ]; then
        echo "Default g++ is older than 13, adding a gcc-toolset"
        for ts in 15 14 13; do
            if dnf -y install "gcc-toolset-$ts" >/dev/null 2>&1; then
                echo "Using gcc-toolset-$ts for the C++20 build"
                break
            fi
        done
    fi
    # shellcheck disable=SC2086
    dnf install -y --setopt=install_weak_deps=False $pkgs
    # CMake 3.28+ is required; EL9's dnf carries 3.26, so take the wheel when the system one is too old.
    if ! cmake --version 2>/dev/null | awk 'NR==1 {split($3, v, "."); exit !(v[1] > 3 || (v[1] == 3 && v[2] >= 28))}'; then
        python3 -m pip install --upgrade "cmake>=3.28"
    fi
elif command -v apt-get >/dev/null; then
    pkgs="build-essential ninja-build git curl zip unzip tar pkg-config patchelf rpm
        autoconf autoconf-archive automake libtool bison flex gperf gettext gettext-base nasm yasm
        libxcb1-dev libx11-dev libxau-dev libxdmcp-dev libgl-dev libvulkan-dev python3 python3-pip
        libxcb-cursor-dev libxcb-util-dev libxcb-image0-dev libxcb-keysyms1-dev
        libxcb-render-util0-dev libxcb-icccm4-dev libxkbcommon-dev libxkbcommon-x11-dev"
    # shellcheck disable=SC2086
    apt-get update && apt-get install -y --no-install-recommends $pkgs
else
    echo "[failed] No dnf or apt-get; install the equivalents of: gcc g++ make ninja autoconf automake libtool nasm yasm pkg-config patchelf rpm-build libxcb-devel xorg-x11-proto-devel" >&2
    exit 1
fi
echo "Done. Next: . scripts/linux/env.sh && ./build.sh"
