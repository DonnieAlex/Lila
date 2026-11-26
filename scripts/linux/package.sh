#!/usr/bin/env bash
# Stages a built Lila tree as a self-contained Linux install (app, Qt plugins, the bundled Python runtime and every
# shared library it needs), then packs it as a relocatable tarball and an RPM.
#
#   scripts/linux/package.sh [config] [build dir] [out dir]      defaults: Release build build/packages
#
# The RPM is what the release workflow builds inside a Rocky Linux 9 container, so its glibc/GLIBCXX floor is EL9.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CONFIG="${1:-Release}"
BUILD="${2:-build}"
OUT="${3:-$ROOT/$BUILD/packages}"
BIN="$ROOT/$BUILD/bin/$CONFIG"
VERSION="$(sed -n 's/^project(Lila VERSION \([0-9.]*\).*/\1/p' "$ROOT/CMakeLists.txt")"
[ -n "$VERSION" ] || { echo "[failed] Could not read the version from CMakeLists.txt"; exit 1; }
ARCH="$(uname -m)"
NAME="Lila-$VERSION-linux-$ARCH"
# Absolute from here on: rpmbuild's %install runs with its own working directory.
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
STAGE="$OUT/$NAME"

[ -x "$BIN/lila" ] || { echo "[failed] No $BIN/lila. Build $CONFIG first: ./build.sh $BUILD $CONFIG"; exit 1; }
[ -n "${LILA_PYTHON_DIR:-}" ] || { echo "[failed] LILA_PYTHON_DIR is not set. Source scripts/linux/env.sh first."; exit 1; }
command -v patchelf >/dev/null || { echo "[failed] patchelf not found. Run scripts/linux/deps.sh."; exit 1; }

# glibc and the dynamic loader are the floor the package is built against, never shipped: a bundled libc would be loaded
# through the rpath and mixed with whatever loader the target machine has. libstdc++ and libgcc_s *are* shipped, since a
# GCC 13+ toolset compiles this and Enterprise Linux 9's system copies are older than that.
is_baseline() {
    case "$1" in
        linux-vdso*|ld-linux*|libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|libutil.so*|libnsl.so*|libcrypt.so*|libanl.so*)
            return 0 ;;
    esac
    return 1
}

# The GL/EGL dispatch libraries belong to the machine's graphics stack: they find the vendor driver through this system's
# glvnd configuration, so a bundled copy from another distribution runs the wrong driver. Both artifacts declare Mesa and
# the Vulkan loader as requirements instead.
is_system_graphics() {
    case "$1" in
        libGL.so*|libGLX.so*|libGLdispatch.so*|libOpenGL.so*|libEGL.so*|libGLESv2.so*|libvulkan.so*)
            return 0 ;;
    esac
    return 1
}

echo "== Staging $NAME from $BIN"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -a "$BIN/." "$STAGE/"

# Build leftovers and test executables.
rm -rf "$STAGE"/*_tests "$STAGE"/lila_crashtest "$STAGE"/__pycache__ "$STAGE"/imgui.ini
find "$STAGE" -name '*.pdb' -o -name '*.ilk' -o -name '*.old*' -o -name '__pycache__' | xargs -r rm -rf
# Staged python packages carry a cache too.
find "$STAGE" -type d -name '__pycache__' | xargs -r rm -rf

cp -a "$ROOT/resources" "$STAGE/resources"
cp -a "$ROOT/python" "$STAGE/python"
rm -rf "$STAGE/python/tests"
find "$STAGE/python" -type d -name '__pycache__' | xargs -r rm -rf
cp -a "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-NOTICES.md" "$STAGE/"

# The embedded interpreter: the whole install_only tree, minus what only a dev machine needs.
echo "== Bundling Python from $LILA_PYTHON_DIR"
mkdir -p "$STAGE/python-runtime"
cp -a "$LILA_PYTHON_DIR/bin" "$LILA_PYTHON_DIR/lib" "$STAGE/python-runtime/"
# Tcl/Tk (with the interpreter's _tkinter) is only there for tkinter, which Lila never uses; their libraries also carry
# the download's build-time rpath.
for drop in include share lib/pkgconfig lib/python3.*/config-* lib/python3.*/test lib/python3.*/idlelib \
            lib/python3.*/tkinter lib/python3.*/turtledemo lib/python3.*/ensurepip lib/python3.*/lib2to3 \
            lib/python3.*/lib-dynload/_tkinter* \
            lib/python3.*/site-packages/pip lib/python3.*/site-packages/setuptools \
            lib/tcl* lib/tk* lib/itcl* lib/thread* lib/libtcl* lib/libtk* \
            bin/pip bin/pip3 bin/pip3.* bin/f2py bin/numpy-config bin/pydoc3.* bin/idle3.* bin/python3*-config; do
    # shellcheck disable=SC2086
    rm -rf $STAGE/python-runtime/$drop
done
find "$STAGE/python-runtime" -name '__pycache__' | xargs -r rm -rf

# Qt loads plugins at run time: ship them beside the app and point qt.conf at them.
QT_PLUGINS=""
for cand in "${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/Qt6/plugins" \
            "${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/Qt/plugins" \
            "${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/plugins" \
            "${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/qt6/plugins"; do
    if [ -d "$cand" ]; then QT_PLUGINS="$cand"; break; fi
done
[ -n "$QT_PLUGINS" ] || { echo "[failed] No Qt plugin folder under vcpkg_installed; Qt is a build dependency."; exit 1; }
echo "== Bundling Qt plugins from $QT_PLUGINS"
mkdir -p "$STAGE/qt-plugins"
for group in "$QT_PLUGINS"/*/; do
    cp -a "$group" "$STAGE/qt-plugins/"
done
cat > "$STAGE/qt.conf" <<'EOF'
[Paths]
Prefix = .
Plugins = qt-plugins
EOF

# Everything the app, its libraries and its extensions need from outside the stage lands in lib/.
echo "== Collecting shared library dependencies"
# LILA_EXTRA_LIB_DIRS: folders to resolve libraries from when they live outside the usual system paths.
# vcpkg's lib comes before the system's: a distro that ships its own Qt would otherwise satisfy libQt6*.so from /lib64
# and the bundle would end up with two Qt versions.
SEARCH_PATH="$STAGE:$STAGE/lib"
if [ -d "${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/lib" ]; then
    SEARCH_PATH="$SEARCH_PATH:${VCPKG_INSTALLED_DIR:-$ROOT/vcpkg_installed}/x64-linux/lib"
fi
SEARCH_PATH="$SEARCH_PATH${LILA_EXTRA_LIB_DIRS:+:$LILA_EXTRA_LIB_DIRS}"
ELFS="$OUT/elfs.txt"
mkdir -p "$STAGE/lib"
# The bundled interpreter's own binaries and modules are listed too: the download's rpaths name its build machine.
scan() {
    find "$STAGE/extensions" "$STAGE/lib" "$STAGE/qt-plugins" -type f \( -name '*.so*' -o -name '*.lilaext' \) 2>/dev/null || true
    find "$STAGE/python-runtime" -type f \( -name '*.so*' -o -name 'python3*' \) 2>/dev/null || true
    find "$STAGE" -maxdepth 1 -type f \( -name 'lila' -o -name 'lilabatch' -o -name '*.so*' \) 2>/dev/null || true
}
scan > "$ELFS" || true
while read -r elf; do
    LD_LIBRARY_PATH="$SEARCH_PATH" ldd "$elf" 2>/dev/null || true
done < "$ELFS" | awk '/=>/ && $3 ~ /^\// {print $3}' | sort -u > "$OUT/deps.txt"

while read -r lib; do
    is_baseline "$(basename "$lib")" && continue
    is_system_graphics "$(basename "$lib")" && continue
    case "$lib" in
        "$STAGE"/*|"$BIN"/*|"$LILA_PYTHON_DIR"/*) continue ;;
    esac
    # First name wins: the search order above put the copy Lila was built against ahead of anything with the same name.
    [ -e "$STAGE/lib/$(basename "$lib")" ] && continue
    cp -Lf "$lib" "$STAGE/lib/$(basename "$lib")"
done < "$OUT/deps.txt"

# Rescan: the bundled libraries above are new files.
scan > "$ELFS" || true

# Relocatable: $ORIGIN and every parent up to the app root, then the app root's lib and python-runtime/lib. Extension
# bundles are folders (<Id>.lilaext/), so their libraries sit deeper than the flat ones.
echo "== Rewriting rpaths"
set_rpath() {
    local elf="$1" dir rel rpath acc part current entry
    local -a parts entries
    rel="${elf#"$STAGE"/}"
    dir="$(dirname "$rel")"
    if [ "$dir" = "." ]; then
        rpath='$ORIGIN:$ORIGIN/lib:$ORIGIN/python-runtime/lib'
    else
        acc='$ORIGIN'
        rpath='$ORIGIN'
        IFS='/' read -ra parts <<< "$dir"
        for part in "${parts[@]}"; do
            acc="$acc/.."
            rpath="$rpath:$acc"
        done
        rpath="$rpath:$acc/lib:$acc/python-runtime/lib"
    fi
    # Keep the relative entries the library already had: numpy reaches its bundled OpenBLAS through
    # $ORIGIN/../../../numpy.libs, Qt's plugins through their own $ORIGIN paths. Absolute entries name the machine it was
    # built on, so they go.
    current="$(patchelf --print-rpath "$elf" 2>/dev/null || true)"
    if [ -n "$current" ]; then
        IFS=':' read -ra entries <<< "$current"
        for entry in "${entries[@]}"; do
            case "$entry" in
                '$ORIGIN'*|'${ORIGIN}'*) rpath="$rpath:$entry" ;;
            esac
        done
    fi
    rpath="$(printf '%s' "$rpath" | tr ':' '\n' | awk 'NF && !seen[$0]++' | paste -sd: -)"
    patchelf --set-rpath "$rpath" "$elf"
}
while read -r elf; do
    # python3.14-config and friends are shell scripts that match the scan.
    [ "$(head -c 4 "$elf" 2>/dev/null | od -An -c | tr -d ' \n')" = '177ELF' ] || continue
    set_rpath "$elf"
done < "$ELFS"

# Anything still unresolved would only show up on a user's machine.
if LD_LIBRARY_PATH= ldd "$STAGE/lila" | grep -q 'not found'; then
    echo "[failed] Missing libraries for lila:" >&2
    LD_LIBRARY_PATH= ldd "$STAGE/lila" | grep 'not found' >&2
    exit 1
fi
for elf in $(find "$STAGE/extensions" -type f -name '*.lilaext'); do
    if LD_LIBRARY_PATH= ldd "$elf" 2>/dev/null | grep -q 'not found'; then
        echo "[failed] Missing libraries for $(basename "$elf"):" >&2
        LD_LIBRARY_PATH= ldd "$elf" 2>/dev/null | grep 'not found' >&2
        exit 1
    fi
done

# Symbols go: the tarball and RPM are shipping artifacts, and the unstripped libraries are several hundred MB.
if [ "${LILA_STRIP:-1}" = 1 ]; then
    echo "== Stripping"
    while read -r elf; do
        [ "$(head -c 4 "$elf" 2>/dev/null | od -An -c | tr -d ' \n')" = '177ELF' ] || continue
        strip --strip-unneeded "$elf" 2>/dev/null || true
    done < "$ELFS"
fi

echo "== Smoke test"
export LILA_CONFIG_DIR="$OUT/smoke-config"
if ! "$STAGE/lila" --version; then
    echo "[failed] The staged lila does not run" >&2
    exit 1
fi
if ! "$STAGE/lilabatch" -c "import lila; print('lila batch ok', lila.__file__)"; then
    echo "[failed] The staged lilabatch does not start (Python or resources missing)" >&2
    exit 1
fi
rm -rf "$LILA_CONFIG_DIR"

echo "== Tarball"
tar -C "$OUT" --sort=name --owner=0 --group=0 --numeric-owner -czf "$OUT/$NAME.tar.gz" "$NAME"

echo "== RPM"
TOP="$OUT/rpmbuild"
rm -rf "$TOP"
mkdir -p "$TOP/SPECS" "$TOP/SOURCES" "$TOP/BUILD" "$TOP/BUILDROOT" "$TOP/RPMS" "$TOP/SRPMS"
cp "$ROOT/LICENSE" "$ROOT/THIRD-PARTY-NOTICES.md" "$ROOT/packaging/linux/lila.desktop" \
   "$ROOT/packaging/linux/lila-mime.xml" "$ROOT"/resources/icons/icon_*.png "$TOP/SOURCES/"
sed -e "s|@VERSION@|$VERSION|g" \
    -e "s|@RELEASE_SUFFIX@|%{?dist}|g" \
    -e "s|@CHANGELOG_DATE@|$(LC_ALL=C date +'%a %b %d %Y')|g" \
    "$ROOT/packaging/linux/lila.spec.in" > "$TOP/SPECS/lila.spec"
rpmbuild -bb --define "_topdir $TOP" --define "_stagedir $STAGE" \
    --define "_build_id_links none" --quiet "$TOP/SPECS/lila.spec"
find "$TOP/RPMS" -name '*.rpm' -exec cp -f {} "$OUT/" \;

echo "== Done"
( cd "$OUT" && sha256sum "$NAME.tar.gz" ./*.rpm > sha256sums.txt && cat sha256sums.txt )
