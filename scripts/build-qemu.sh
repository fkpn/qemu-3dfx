#!/usr/bin/env bash
#
# One-shot build of QEMU with the qemu-3dfx Glide/MESA pass-through devices.
#
#   scripts/build-qemu.sh [QEMU_VERSION]
#
# Host platforms:
#   Windows x64  - run from an MSYS2 UCRT64 shell (see BUILDING.md)
#   Linux x64    - run from a normal shell with the build deps installed
#   macOS arm64  - run from a normal shell with Homebrew deps installed
#
# Steps: fetch QEMU source -> copy the hw/3dfx and hw/mesa overlays ->
# apply the matching 0x-qemuNNx-mesa-glide.patch -> stamp this repo's commit
# id (scripts/sign_commit) -> configure -> build -> (Windows) build the host
# OpenGLide DLLs -> install into dist/ with the runtime DLLs it needs.
#
# The commit stamp is how the host QEMU and the guest wrappers recognise each
# other: build the guest wrappers from the SAME commit of this repo.
#
# Environment overrides:
#   QEMU_VERSION     QEMU release to build (default below; arg 1 wins)
#   QEMU_REF         git ref to build instead of tag v$QEMU_VERSION
#   QEMU_GIT         QEMU git URL
#   QEMU_PATCH       patch file to apply (default: picked from the version)
#   WORK_DIR         scratch dir for sources and build (default: ./_work)
#   DIST_DIR         install dir (default: ./dist/qemu-<ver>-3dfx-<host>)
#   TARGETS          QEMU --target-list (default: x86_64-softmmu,i386-softmmu)
#   EXTRA_CONFIGURE  extra arguments for QEMU's configure
#   JOBS             parallel jobs (default: number of CPUs)
#   SKIP_OPENGLIDE=1 do not build the host OpenGLide DLLs (Windows)
#   XTRA_GIT         qemu-xtra git URL (source of OpenGLide)
#   SOURCE_DIR       also collect the matching source code here (for publishing)
#
set -euo pipefail

QEMU_VERSION=${1:-${QEMU_VERSION:-11.1.4}}
QEMU_REF=${QEMU_REF:-v$QEMU_VERSION}
QEMU_GIT=${QEMU_GIT:-https://gitlab.com/qemu-project/qemu.git}
XTRA_GIT=${XTRA_GIT:-https://github.com/kjliew/qemu-xtra.git}
TARGETS=${TARGETS:-x86_64-softmmu,i386-softmmu}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=${WORK_DIR:-$REPO/_work}

msg() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
    MINGW*|MSYS*)
        HOST=windows
        [ "${MSYSTEM:-}" = UCRT64 ] || die "run this from an MSYS2 UCRT64 shell (MSYSTEM=$MSYSTEM)"
        ;;
    Linux)  HOST=linux ;;
    Darwin) HOST=macos ;;
    *)      die "unsupported host $(uname -s)" ;;
esac
ARCH=$(uname -m)
DIST=${DIST_DIR:-$REPO/dist/qemu-$QEMU_VERSION-3dfx-$HOST-$ARCH}
SRC=$WORK/qemu-$QEMU_VERSION
BUILD=$WORK/build-$QEMU_VERSION

# --- pick the patch for this QEMU major.minor -------------------------------
if [ -z "${QEMU_PATCH:-}" ]; then
    MM=$(echo "$QEMU_VERSION" | sed -E 's/^([0-9]+)\.([0-9]+).*/\1\2/')
    QEMU_PATCH=$(ls "$REPO"/0?-qemu"${MM}"x-mesa-glide.patch 2>/dev/null | head -n 1 || true)
    [ -n "$QEMU_PATCH" ] || die "no 0?-qemu${MM}x-mesa-glide.patch for QEMU $QEMU_VERSION; set QEMU_PATCH"
fi
[ -f "$QEMU_PATCH" ] || die "patch not found: $QEMU_PATCH"

REV=$(git -C "$REPO" rev-parse --short HEAD)
if [ -n "$(git -C "$REPO" status --porcelain --untracked-files=no)" ]; then
    printf '\033[1;33mWARNING: %s has uncommitted changes; the build is stamped %s,\n' "$REPO" "$REV"
    printf 'guest wrappers must be built from the same commit.\033[0m\n'
fi

msg "QEMU $QEMU_VERSION ($QEMU_REF) + $(basename "$QEMU_PATCH"), stamp $REV, host $HOST-$ARCH"
mkdir -p "$WORK"

# --- 1. QEMU source (pristine every run) ------------------------------------
if [ -d "$SRC/.git" ]; then
    msg "Resetting $SRC"
    git -C "$SRC" reset -q --hard
    git -C "$SRC" clean -qfdx
else
    msg "Cloning QEMU $QEMU_REF"
    git -c core.autocrlf=false -c advice.detachedHead=false \
        clone --depth 1 --branch "$QEMU_REF" "$QEMU_GIT" "$SRC"
fi

# --- 2. overlay + patch + stamp ---------------------------------------------
msg "Applying qemu-3dfx overlay and patch"
cp -R "$REPO/qemu-0/hw/3dfx" "$REPO/qemu-1/hw/mesa" "$SRC/hw/"
(cd "$SRC" && patch -p0 --forward --no-backup-if-mismatch -i "$QEMU_PATCH")
# General QEMU fixes (not 3dfx specific), applied in name order. A fix that
# upstream QEMU has since merged no longer applies and is skipped with a note.
for p in "$REPO"/patches/qemu/*.patch; do
    [ -f "$p" ] || continue
    if (cd "$SRC" && patch -p1 --forward --dry-run -s -i "$p" >/dev/null 2>&1); then
        echo "applying $(basename "$p")"
        (cd "$SRC" && patch -p1 --forward --no-backup-if-mismatch -s -i "$p")
    else
        printf '\033[1;33mskipping %s: does not apply (already upstream?)\033[0m\n' "$(basename "$p")"
    fi
done
(cd "$SRC" && bash "$REPO/scripts/sign_commit" -git="$REPO")
if [ "$HOST" = windows ]; then
    # Without Developer Mode Windows refuses symlinks (WinError 1314) and QEMU's
    # configure aborts building its run-from-build-dir "qemu-bundle" tree.
    # That tree is not needed for 'make install', so skip it instead of failing.
    perl -0pi -e 's/(os\.symlink\(source, bundle_dest\)\n    except BaseException as e:\n)/$1        if os.name == "nt" and getattr(e, "winerror", 0) == 1314:\n            continue\n/' \
        "$SRC/scripts/symlink-install-tree.py"
fi

# --- 3. configure ----------------------------------------------------------
case $HOST in
    windows) HOST_ARGS=(--enable-whpx --disable-gtk) ;;
    linux)   HOST_ARGS=(--enable-kvm) ;;
    macos)   HOST_ARGS=(--enable-hvf --enable-cocoa) ;;
esac
msg "Configuring"
rm -rf "$BUILD"; mkdir -p "$BUILD"
# shellcheck disable=SC2086
(cd "$BUILD" && "$SRC/configure" \
    --prefix="$DIST" \
    --target-list="$TARGETS" \
    --enable-sdl \
    --enable-opengl \
    --disable-werror \
    --disable-docs \
    "${HOST_ARGS[@]}" \
    ${EXTRA_CONFIGURE:-})

# --- 4. build + install ----------------------------------------------------
msg "Building with $JOBS jobs"
make -C "$BUILD" -j"$JOBS"
# Keep the user's runtime configs (mesagl.cfg and others) across rebuilds.
CFG_KEEP=$(mktemp -d)
cp -p "$DIST"/*.cfg "$CFG_KEEP"/ 2>/dev/null || true
rm -rf "$DIST"
make -C "$BUILD" install
cp -p "$CFG_KEEP"/*.cfg "$DIST"/ 2>/dev/null || true
rm -rf "$CFG_KEEP"

# --- 5. host OpenGLide (Glide -> OpenGL on the host; Windows) ---------------
if [ "$HOST" = windows ] && [ "${SKIP_OPENGLIDE:-0}" != 1 ]; then
    msg "Building host OpenGLide"
    XTRA=$WORK/qemu-xtra
    if [ -d "$XTRA/.git" ]; then
        git -C "$XTRA" fetch -q --depth 1 origin HEAD && git -C "$XTRA" reset -q --hard FETCH_HEAD
        git -C "$XTRA" clean -qfdx
    else
        git -c core.autocrlf=false clone --depth 1 "$XTRA_GIT" "$XTRA"
    fi
    (cd "$XTRA/openglide" && bash ./bootstrap)
    rm -rf "$WORK/openglide-build"; mkdir -p "$WORK/openglide-build"
    (cd "$WORK/openglide-build" && "$XTRA/openglide/configure" --disable-sdl && make -j"$JOBS")
    cp -v "$WORK"/openglide-build/.libs/libglide2x.dll "$WORK"/openglide-build/.libs/libglide3x.dll "$DIST/"
fi

# --- 6. runtime DLLs (Windows) ---------------------------------------------
if [ "$HOST" = windows ]; then
    msg "Collecting runtime DLLs from $MINGW_PREFIX"
    # DLLs loaded with LoadLibrary at run time, invisible to ldd. MSYS2's SDL2
    # is sdl2-compat, which loads SDL3.dll (and shows a modal error box without it).
    for dll in SDL3.dll; do
        [ -f "$MINGW_PREFIX/bin/$dll" ] && cp -u "$MINGW_PREFIX/bin/$dll" "$DIST/"
    done
    for f in "$DIST"/*.exe "$DIST"/*.dll; do ldd "$f"; done 2>/dev/null \
        | awk '{print $3}' | grep -i "^$MINGW_PREFIX/bin/" | sort -u \
        | while read -r dll; do cp -u "$dll" "$DIST/"; done

    # Where each of those DLLs comes from, with its license and source package
    {
        echo "Unmodified MSYS2 packages whose DLLs are in this folder."
        for f in "$DIST"/*.dll; do
            b=$MINGW_PREFIX/bin/${f##*/}
            if [ -f "$b" ]; then pacman -Qqo "$b" 2>/dev/null || true; fi
        done | sort -u | while read -r pkg; do
            v=$(pacman -Q "$pkg" | awk '{print $2}')
            base=$(awk '/^%BASE%$/{getline; print; exit}' "/var/lib/pacman/local/$pkg-$v/desc")
            dlls=$(pacman -Qql "$pkg" | sed -n 's|.*/bin/\([^/]*\.dll\)$|\1|p' |
                while read -r d; do if [ -f "$DIST/$d" ]; then printf '%s ' "$d"; fi; done)
            echo
            echo "$pkg $v"
            echo "  DLLs:    $dlls"
            echo "  License: $(LC_ALL=C pacman -Qi "$pkg" | sed -n 's/^Licenses *: //p')"
            echo "  Source:  https://repo.msys2.org/mingw/sources/${base:-$pkg}-$v.src.tar.zst"
        done
    } > "$DIST/runtime-dlls.txt"
fi
cp "$SRC/COPYING" "$SRC/COPYING.LIB" "$DIST/"

cat > "$DIST/version.txt" <<EOF
QEMU $QEMU_VERSION with qemu-3dfx
Commit:   $REV ($(git -C "$REPO" remote get-url origin 2>/dev/null || echo local))
Patch:    $(basename "$QEMU_PATCH")
Host:     $HOST-$ARCH
Built:    $(date -u '+%Y-%m-%d %H:%M UTC')
Source:   $(git -C "$REPO" remote get-url origin 2>/dev/null || echo local) at the commit above, and
          https://download.qemu.org/qemu-$QEMU_VERSION.tar.xz
          CI builds: the source-qemu download of the same run has all of it.
License:  GPL-2.0 (COPYING). Bundled libraries: runtime-dlls.txt
EOF

if [ -n "${SOURCE_DIR:-}" ]; then
    msg "Collecting source code"
    bash "$REPO/scripts/source-bundle.sh" qemu "$QEMU_VERSION" "$WORK" "$SOURCE_DIR"
fi

msg "Done: $DIST"
"$DIST"/qemu-system-x86_64* --version || true
