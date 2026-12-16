#!/usr/bin/env bash
#
# Collect the source code that belongs to a set of binaries, so that both can
# be published side by side (GPL and LGPL ask for this).
#
#   scripts/source-bundle.sh qemu    QEMU_VERSION WORK_DIR    OUT_DIR
#   scripts/source-bundle.sh wined3d WINE_VERSION WINED3D_SRC OUT_DIR
#
# build-qemu.sh and build-wined3d.sh call this after a build when SOURCE_DIR is
# set. CI uploads the result as the source-* artifacts.
#
set -euo pipefail

[ $# = 4 ] || { sed -n '3,12p' "$0"; exit 2; }
KIND=$1 VER=$2 FROM=$(cd "$3" && pwd)
mkdir -p "$4"; OUT=$(cd "$4" && pwd)
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REV=$(git -C "$REPO" rev-parse --short HEAD)

die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
# archive GIT_DIR NAME: the committed files, with their original line endings
archive() {
    git -C "$1" -c core.autocrlf=false archive --format=tar --prefix="$2/" HEAD | gzip -9n > "$OUT/$2.tar.gz"
}
origin() { git -C "$1" remote get-url origin 2>/dev/null || echo "(local)"; }

# This repo: overlays, patches, wrappers and all build scripts
archive "$REPO" "qemu-3dfx-$REV"
# Local edits, if any (a checkout with CRLF line endings does not count)
D=$OUT/qemu-3dfx-$REV-uncommitted.diff
git -C "$REPO" diff --binary --ignore-cr-at-eol HEAD > "$D"
[ -s "$D" ] || rm -f "$D"

case $KIND in
qemu)
    # The release tarball also has the sources of the firmware in share/
    TAR=qemu-$VER.tar.xz
    curl -fsSL --retry 3 -o "$OUT/$TAR" "https://download.qemu.org/$TAR"
    xz -t "$OUT/$TAR" || die "bad download: $TAR"
    XTRA_LINE=
    if [ -d "$FROM/qemu-xtra/.git" ]; then
        X=$(git -C "$FROM/qemu-xtra" rev-parse --short HEAD)
        archive "$FROM/qemu-xtra" "qemu-xtra-$X"
        XTRA_LINE="qemu-xtra-$X.tar.gz
    OpenGLide, the source of libglide2x.dll and libglide3x.dll (LGPL-2.1+)
    from $(origin "$FROM/qemu-xtra")"
    fi
    cat > "$OUT/README.txt" <<TXT
Source code for QEMU $VER with qemu-3dfx, commit $REV

$TAR
    QEMU as released (GPL-2.0), with its firmware sources
qemu-3dfx-$REV.tar.gz
    $(origin "$REPO")
    the changes to QEMU (qemu-0/, qemu-1/, 0?-qemu*.patch, patches/qemu/),
    the guest wrappers and the build scripts
$XTRA_LINE

To rebuild: follow BUILDING.md in qemu-3dfx-$REV.tar.gz. In short, from a git
clone of that repository at commit $REV:
    bash scripts/build-qemu.sh $VER

The other DLLs next to QEMU are unmodified MSYS2 packages. runtime-dlls.txt in
the QEMU folder lists each package, its license and its source package.
TXT
    ;;
wined3d)
    TAR=
    for f in "$FROM/wine-$VER".tar.*; do [ -f "$f" ] && TAR=$f; done
    [ -n "$TAR" ] || die "no Wine $VER source archive in $FROM"
    [ -d "$FROM/wine-$VER" ] || die "no built Wine tree: $FROM/wine-$VER"
    cp "$TAR" "$OUT/"

    # What the build changed in Wine's own files (line endings aside). Files it added are not Wine's
    # and show up as "Only in ..." lines; they come from wined3d-windows.
    T=$(mktemp -d "$OUT/.orig.XXXXXX"); trap 'rm -rf "$T"' EXIT
    tar xf "$TAR" -C "$T" "wine-$VER/dlls" "wine-$VER/include" "wine-$VER/libs" "wine-$VER/COPYING.LIB" ||
        die "cannot unpack $TAR"
    mv "$T/wine-$VER" "$T/wine-$VER.orig"
    for d in dlls include libs; do
        (cd "$T" && diff -ru --strip-trailing-cr "wine-$VER.orig/$d" "$FROM/wine-$VER/$d") || [ $? = 1 ] || die "diff failed in $d"
    done | sed "s|$FROM/||g" > "$OUT/wine-$VER-changes.diff"
    [ -s "$OUT/wine-$VER-changes.diff" ] || die "no changes found in Wine $VER"
    cp "$T/wine-$VER.orig/COPYING.LIB" "$OUT/"

    # wine9x and its submodules
    SUBS=
    while read -r path; do
        n=$(basename "$path")-$(git -C "$FROM/$path" rev-parse --short HEAD)
        archive "$FROM/$path" "$n"
        SUBS="$SUBS$n.tar.gz
    from $(origin "$FROM/$path")
"
    done < <(cd "$FROM" && git submodule foreach --quiet --recursive 'echo "$displaypath"')
    W=$(git -C "$FROM" rev-parse HEAD)
    cat > "$OUT/README.txt" <<TXT
Source code for the WineD3D DLLs built from Wine $VER
(DDRAW.DLL, D3D8.DLL, D3D9.DLL, WINED3D.DLL; LGPL-2.1+, see COPYING.LIB)

$(basename "$TAR")
    Wine as released, from https://dl.winehq.org/wine/source/
wine-$VER-changes.diff
    every change the build made to Wine's files (built $(date -u +%Y-%m-%d))
qemu-3dfx-$REV.tar.gz
    $(origin "$REPO")
    scripts/build-wined3d.sh and our fixes in patches/wined3d/
${SUBS}
Not in this bundle: wined3d-windows by startergo, with the build system and the
extra C files compiled into the DLLs. It has no license text yet, so it is not
copied here. The exact version used is public:
    $(origin "$FROM")
    commit $W
    original: https://github.com/startergo/wined3d-windows

To rebuild, in an MSYS2 MINGW32 shell, from a git clone of qemu-3dfx at $REV:
    bash scripts/build-wined3d.sh --pin-toolchain $VER
It downloads Wine and wined3d-windows and applies all changes.
TXT
    ;;
*) die "unknown kind $KIND" ;;
esac

(cd "$OUT" && sha256sum $(find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%f\n' | sort) > SHA256SUMS)
echo "Source bundle: $OUT"
ls -l "$OUT"
