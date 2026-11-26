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
    # Enterprise Linux keeps build tools out of its default repos: ninja, nasm, yasm, autoconf-archive and the xcb
    # extension headers are in CRB, patchelf is in EPEL. Both are standard for a build machine; enabling them is cheap and
    # the individual installs below report anything a release still does not carry.
    dnf install -y -q dnf-plugins-core >/dev/null 2>&1 || true
    # dnf4 (EL9) takes --set-enabled, dnf5 (EL10) takes "setopt repo.enabled=1".
    if dnf config-manager --set-enabled crb >/dev/null 2>&1 || dnf config-manager setopt crb.enabled=1 >/dev/null 2>&1; then
        echo "Enabled the CRB repository"
    fi
    dnf install -y -q epel-release >/dev/null 2>&1 || true
    # C++20 <format> needs GCC 13+, which Enterprise Linux 9's default GCC 11 doesn't have.
    gcc_major=""
    if command -v g++ >/dev/null; then
        gcc_major="$(g++ -dumpversion 2>/dev/null | cut -d. -f1 || true)"
    fi
    if [ -z "$gcc_major" ] || [ "$gcc_major" -lt 13 ]; then
        echo "No GCC 13+ yet, adding a gcc-toolset"
        # GCC 14 first: that is the toolset the Linux build is developed and packaged against; 15 and 13 still work.
        for ts in 14 15 13; do
            if dnf -y install "gcc-toolset-$ts" >/dev/null 2>&1; then
                echo "Using gcc-toolset-$ts for the C++20 build"
                break
            fi
        done
    fi
    # gcc, autotools and nasm/yasm: vcpkg builds most ports from source, ffmpeg assembles with nasm.
    # libxcb-devel/xorg-x11-proto-devel: src/render links X11::xcb.  rpm-build + patchelf: scripts/linux/package.sh.
    # Enterprise Linux splits perl's core modules into packages that nothing else pulls in, and configure scripts need
    # them (openssl's wants FindBin and Time::Piece, libxcrypt's wants open). Naming them as dnf provides installs
    # whichever package carries each one, on any Enterprise Linux release.
    perl_modules="perl(open) perl(encoding) perl(FindBin) perl(Time::Piece) perl(Time::HiRes) perl(IPC::Cmd)
        perl(ExtUtils::MakeMaker) perl(Getopt::Long) perl(Data::Dumper) perl(File::Temp) perl(File::Path)
        perl(File::Basename) perl(File::Copy) perl(File::Spec) perl(Pod::Usage) perl(Digest::SHA) perl(Archive::Tar)
        perl(IO::Compress::Gzip) perl(JSON::PP) perl(Encode) perl(Cwd) perl(Config) perl(Test::More)"
    # curl is not listed: the image's curl-minimal conflicts with the full curl package and already provides the binary.
    pkgs="gcc gcc-c++ make ninja-build git zip unzip tar which pkgconf-pkg-config patchelf rpm-build
        autoconf autoconf-archive automake libtool bison flex gperf gettext gettext-devel patch
        nasm yasm
        libxcb-devel xorg-x11-proto-devel libX11-devel libXau-devel libXdmcp-devel
        xcb-util-cursor-devel xcb-util-devel xcb-util-image-devel xcb-util-keysyms-devel
        xcb-util-renderutil-devel xcb-util-wm-devel libxkbcommon-devel libxkbcommon-x11-devel
        mesa-libGL-devel vulkan-loader-devel kernel-headers python3 python3-pip $perl_modules"
    # One unknown name fails dnf's whole transaction, and which repos are enabled differs per release, so fall back to
    # one package at a time and report what this system does not carry.
    if ! dnf install -y --setopt=install_weak_deps=False $pkgs; then
        missing=()
        for pkg in $pkgs; do
            dnf install -y -q --setopt=install_weak_deps=False "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
        done
        if [ ${#missing[@]} -gt 0 ]; then
            echo "[warn] not in this system's enabled repos: ${missing[*]}"
        fi
    fi
    # Enterprise Linux ships autoconf 2.69, and gperf (a fontconfig dependency) needs 2.70 or newer for its configure.ac.
    if ! autoconf --version 2>/dev/null | awk 'NR==1 {split($NF, v, "."); exit !(v[1] > 2 || (v[1] == 2 && v[2] >= 70))}'; then
        echo "Building autoconf 2.72 into /usr/local (the distro's 2.69 is too old for gperf)"
        autoconf_tmp="$(mktemp -d)"
        curl -sSfL https://ftp.gnu.org/gnu/autoconf/autoconf-2.72.tar.gz | tar -xz -C "$autoconf_tmp"
        ( cd "$autoconf_tmp/autoconf-2.72" && ./configure --prefix=/usr/local >/dev/null \
            && make -j"$(nproc)" >/dev/null && make install >/dev/null )
        rm -rf "$autoconf_tmp"
        hash -r
        autoconf --version | head -n1
    fi
    # CMake 3.28+ is required; EL9's dnf carries 3.26, so take the wheel when the system one is too old.
    if ! { command -v cmake >/dev/null && cmake --version 2>/dev/null | awk 'NR==1 {split($3, v, "."); exit !(v[1] > 3 || (v[1] == 3 && v[2] >= 28))}'; }; then
        python3 -m pip install --upgrade "cmake>=3.28"
    fi
    # Everything the build and the packaging step run, checked once: a missing one fails much later otherwise.
    lacking=""
    for tool in gcc g++ make ninja git curl zip unzip tar nasm perl rpmbuild patchelf cmake autoconf aclocal; do
        command -v "$tool" >/dev/null || lacking="$lacking $tool"
    done
    if [ -n "$lacking" ]; then
        echo "[failed] Still missing:$lacking. Enable the CRB repo (autoconf-archive) and EPEL (patchelf), or install them by hand." >&2
        exit 1
    fi
elif command -v apt-get >/dev/null; then
    pkgs="build-essential ninja-build git curl zip unzip tar pkg-config patchelf rpm
        autoconf autoconf-archive automake libtool bison flex gperf gettext gettext-base nasm yasm
        libxcb1-dev libx11-dev libxau-dev libxdmcp-dev libgl-dev libvulkan-dev python3 python3-pip
        libxcb-cursor-dev libxcb-util-dev libxcb-image0-dev libxcb-keysyms1-dev
        libxcb-render-util0-dev libxcb-icccm4-dev libxkbcommon-dev libxkbcommon-x11-dev"
    # shellcheck disable=SC2086
    apt-get update && apt-get install -y --no-install-recommends $pkgs
    if ! cmake --version 2>/dev/null | awk 'NR==1 {split($3, v, "."); exit !(v[1] > 3 || (v[1] == 3 && v[2] >= 28))}'; then
        python3 -m pip install --upgrade "cmake>=3.28"
    fi
else
    echo "[failed] No dnf or apt-get; install the equivalents of: gcc g++ make ninja autoconf automake libtool nasm yasm pkg-config patchelf rpm-build libxcb-devel xorg-x11-proto-devel" >&2
    exit 1
fi
echo "Done. Next: . scripts/linux/env.sh && ./build.sh"
