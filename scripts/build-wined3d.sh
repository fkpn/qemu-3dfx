#!/usr/bin/env bash
#
# Build WineD3D (ddraw/d3d8/d3d9/wined3d DLLs) for Windows 9x/XP guests from
# source, using startergo/wined3d-windows (which in turn uses crag-hack/wine9x
# as its wine9x-support submodule). These DLLs carry the qemu-3dfx hooks
# (DirectDraw HAL enumeration, ddthru routing to the system DirectDraw) and
# render through the qemu-3dfx OPENGL32.DLL wrapper.
#
#   scripts/build-wined3d.sh [--pin-toolchain] [WINE_VERSION ...]
#
# Run from an MSYS2 **MINGW32** shell. Default versions: see WINE_VERSIONS.
#
# --pin-toolchain  install the toolchain wined3d-windows is validated with
#                  (GCC 14.2 + mingw-w64 CRT 12.0, i686) over the MINGW32 one.
#                  Newer CRTs import msvcrt functions Win98 lacks. This
#                  DOWNGRADES the MINGW32 gcc of the MSYS2 install; CI uses it,
#                  locally restore with: pacman -Syu
#
# Environment overrides:
#   WINED3D_GIT  source repo   (default: our fork of startergo/wined3d-windows,
#                which keeps the pinned commit available)
#   WINED3D_REF  pinned commit (default below; bump deliberately and test)
#   DIST_DIR     output dir    (default: ./dist/wined3d)
#   SOURCE_DIR   also collect the matching source code here, one folder per Wine
#                version (for publishing)
#
set -euo pipefail

WINED3D_GIT=${WINED3D_GIT:-https://github.com/fkpn/wined3d-windows}
WINED3D_REF=${WINED3D_REF:-f2546c960ee4b8f9bd905b9dbe9d1b4eb7b386c4}
WINE_VERSIONS_DEFAULT="6.0.4"

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=${WORK_DIR:-$REPO/_work}
SRC=$WORK/wined3d-windows
DIST=${DIST_DIR:-$REPO/dist/wined3d}

msg() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

PIN=0
VERSIONS=()
for a in "$@"; do
    case $a in
        --pin-toolchain) PIN=1 ;;
        -*) die "unknown option $a" ;;
        *) VERSIONS+=("$a") ;;
    esac
done
[ ${#VERSIONS[@]} -gt 0 ] || read -r -a VERSIONS <<< "$WINE_VERSIONS_DEFAULT"

[ "${MSYSTEM:-}" = MINGW32 ] || die "run this from an MSYS2 MINGW32 shell (MSYSTEM=${MSYSTEM:-?})"

# --- 1. source at the pinned commit -----------------------------------------
msg "wined3d-windows @ ${WINED3D_REF:0:12}"
if [ ! -d "$SRC/.git" ]; then
    git -c core.autocrlf=false clone "$WINED3D_GIT" "$SRC"
fi
git -C "$SRC" fetch -q origin "$WINED3D_REF" 2>/dev/null || git -C "$SRC" fetch -q origin
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "$WINED3D_REF"
git -C "$SRC" -c core.autocrlf=false submodule update -q --init --recursive --force
# Our fixes on top of the pinned commit (the checkout above reset any earlier ones)
for p in "$REPO"/patches/wined3d/*.patch; do
    [ -f "$p" ] || continue
    echo "applying ${p##*/}"
    git -C "$SRC" apply "$p"
done

# --- 2. toolchain ------------------------------------------------------------
if [ $PIN = 1 ]; then
    msg "Installing pinned i686 toolchain (GCC 14.2, CRT 12.0)"
    # Same package set as wined3d-windows' CI. Its release mirrors them because
    # MSYS2 prunes old versions; repo.msys2.org is the fallback. pacman checks
    # each package's MSYS2 signature (.sig) when installing.
    REL=https://github.com/startergo/wined3d-windows/releases/download/toolchain-mingw32-1
    BASE=https://repo.msys2.org/mingw/mingw32
    PKGS="
        mingw-w64-i686-headers-git-12.0.0.r487.g9e8f2a7b5-1-any.pkg.tar.zst
        mingw-w64-i686-crt-git-12.0.0.r487.g9e8f2a7b5-1-any.pkg.tar.zst
        mingw-w64-i686-winpthreads-git-12.0.0.r487.g9e8f2a7b5-1-any.pkg.tar.zst
        mingw-w64-i686-libwinpthread-git-12.0.0.r487.g9e8f2a7b5-1-any.pkg.tar.zst
        mingw-w64-i686-windows-default-manifest-6.4-4-any.pkg.tar.zst
        mingw-w64-i686-binutils-2.44-4-any.pkg.tar.zst
        mingw-w64-i686-gcc-14.2.0-3-any.pkg.tar.zst
        mingw-w64-i686-gcc-libs-14.2.0-3-any.pkg.tar.zst
        mingw-w64-i686-gettext-runtime-0.26-2-any.pkg.tar.zst
        mingw-w64-i686-libiconv-1.19-1-any.pkg.tar.zst
        mingw-w64-i686-zlib-1.3.2-2-any.pkg.tar.zst
        mingw-w64-i686-zstd-1.5.7-1-any.pkg.tar.zst
        mingw-w64-i686-gmp-6.3.0-2-any.pkg.tar.zst
        mingw-w64-i686-mpfr-4.2.2-1-any.pkg.tar.zst
        mingw-w64-i686-mpc-1.3.1-2-any.pkg.tar.zst
        mingw-w64-i686-isl-0.27-1-any.pkg.tar.zst
    "
    PK=$WORK/pinned-toolchain; mkdir -p "$PK"
    for f in $PKGS; do
        [ -f "$PK/$f" ] && [ -f "$PK/$f.sig" ] && continue
        for src in "$REL" "$BASE"; do
            if curl -fsSL -o "$PK/$f" "$src/$f" && curl -fsSL -o "$PK/$f.sig" "$src/$f.sig"; then
                echo "$f <- $src"; break
            fi
            rm -f "$PK/$f" "$PK/$f.sig"
        done
        [ -f "$PK/$f" ] || die "cannot download $f"
    done
    # GCC 16 split runtime packages conflict with gcc-libs 14.2, which ships the same DLLs
    for p in libatomic libgomp libquadmath libstdc++ libgfortran; do
        pacman -Q "mingw-w64-i686-$p" >/dev/null 2>&1 && pacman -Rdd --noconfirm "mingw-w64-i686-$p"
    done
    # shellcheck disable=SC2046
    pacman -U --noconfirm --overwrite '*' --nodeps --nodeps $(for f in $PKGS; do printf '%s ' "$PK/$f"; done)
fi
GCCV=$(gcc -dumpversion)
echo "gcc $GCCV ($(command -v gcc))"
case $GCCV in 14.*) ;; *) printf '\033[1;33mWARNING: gcc %s, wined3d-windows is validated with 14.2 (use --pin-toolchain)\033[0m\n' "$GCCV" ;; esac

# --- 3. build ----------------------------------------------------------------
mkdir -p "$DIST"
for v in "${VERSIONS[@]}"; do
    msg "Building Wine $v"
    (cd "$SRC" && bash build-ci.sh --force --versions "$v")
    (cd "$SRC" && python docker/verify_imports.py "$v")
    rm -rf "${DIST:?}/$v"; mkdir -p "$DIST/$v"
    cp "$SRC/output/$v"/*.dll "$DIST/$v/"
    [ -f "$SRC/output/$v/build-timestamp" ] && cp "$SRC/output/$v/build-timestamp" "$DIST/$v/"
    cp "$SRC/wine-$v/COPYING.LIB" "$DIST/$v/"
    if [ -n "${SOURCE_DIR:-}" ]; then
        bash "$REPO/scripts/source-bundle.sh" wined3d "$v" "$SRC" "$SOURCE_DIR/$v"
    fi
done

cat > "$DIST/README.txt" <<EOF
WineD3D for Windows 9x/XP guests (qemu-3dfx)

These DLLs are Wine, modified to run on Windows 9x under qemu-3dfx. They are free
software under the GNU LGPL 2.1 or later (COPYING.LIB): you may share and change
them, and you are entitled to their source code:
 - Wine, as released: https://dl.winehq.org/wine/source/
 - Build system and Windows 9x changes, by startergo:
   $WINED3D_GIT
   commit $WINED3D_REF
   (original: https://github.com/startergo/wined3d-windows)
 - Our fixes (patches/wined3d) and build script (scripts/build-wined3d.sh):
   $(git -C "$REPO" remote get-url origin 2>/dev/null || echo "this repository")
   commit $(git -C "$REPO" rev-parse HEAD)
 - CI builds: the source-wined3d-<version> downloads of the same run hold Wine's
   source, a diff of every change made to it, and notes on how to rebuild.

Each folder holds one Wine version: DDRAW.DLL, D3D8.DLL, D3D9.DLL, WINED3D.DLL.
Faster under QEMU: 4.12.1 to 8.0.2. Newer (9.x-11.x) only for games that need them.

Install (Windows 98):
 1. Once: copy C:\\WINDOWS\\SYSTEM\\DDRAW.DLL (Microsoft's) to
    C:\\WINDOWS\\SYSTEM\\DDRAWWQ.DLL. Keep the original DDRAW.DLL in place.
    Wine's DDRAW.DLL hands some calls to the system DirectDraw via DDRAWWQ.DLL.
 2. Per Direct3D game: copy the four DLLs of ONE version, plus OPENGL32.DLL
    from the qemu-3dfx wrappers, into the game's folder (next to its .exe).
 3. Reboot after adding or removing DLLs (Windows 9x keeps loaded DLLs).
EOF
if command -v unix2dos >/dev/null; then unix2dos -q "$DIST/README.txt"; else sed -i 's/$/\r/' "$DIST/README.txt"; fi
for v in "${VERSIONS[@]}"; do cp "$DIST/README.txt" "$DIST/$v/"; done   # travels with each CI artifact

msg "Done: $DIST"
find "$DIST" -type f | sort
