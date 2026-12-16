#!/usr/bin/env bash
#
# Build the qemu-3dfx GUEST wrappers (the DLLs/drivers installed inside the
# Windows 9x/2000/XP VM) and collect them in dist/.
#
#   scripts/build-wrappers.sh
#
# Hosts:
#   Windows - MSYS2 **MINGW32** shell (32-bit target). Needs:
#             pacman -S mingw-w64-i686-gcc mingw-w64-i686-binutils \
#                       mingw-w64-ucrt-x86_64-tools vim perl
#             (gendef is taken from UCRT64; MSYS2 dropped mingw-w64-i686-tools)
#   Linux   - i686-w64-mingw32 cross toolchain, e.g. on Debian/Ubuntu:
#             apt install gcc-mingw-w64-i686 binutils-mingw-w64-i686 \
#                         mingw-w64-tools xxd perl make git
#
# Optional extras are picked up automatically when their tools are on PATH:
# DJGPP (i586/i686-pc-msdosdjgpp-gcc) for DOS DXE wrappers and Open Watcom
# (wcc386) for the DOS GLIDE2X.OVL.
#
# The wrappers are stamped with this repo's commit id, exactly like QEMU built
# by scripts/build-qemu.sh: use the two from the SAME commit together.
#
# Environment overrides:
#   DIST_DIR   output dir (default: ./dist/wrappers-<commit>)
#
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
REV=$(git -C "$REPO" rev-parse --short HEAD)
DIST=${DIST_DIR:-$REPO/dist/wrappers-$REV}

msg() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
    MINGW32*)
        # gendef lives only in the 64-bit environments now
        command -v gendef >/dev/null || export PATH="$PATH:/ucrt64/bin:/mingw64/bin"
        ;;
    MINGW*|MSYS*) die "run this from an MSYS2 MINGW32 shell (MSYSTEM=${MSYSTEM:-?})" ;;
    Linux|Darwin) command -v i686-w64-mingw32-gcc >/dev/null || die "i686-w64-mingw32-gcc not found" ;;
    *) die "unsupported host $(uname -s)" ;;
esac
command -v gendef >/dev/null || die "gendef not found"

if [ -n "$(git -C "$REPO" status --porcelain --untracked-files=no)" ]; then
    printf '\033[1;33mWARNING: uncommitted changes; wrappers are stamped %s\033[0m\n' "$REV"
fi

for w in 3dfx mesa; do
    msg "Building $w wrappers ($REV)"
    B=$REPO/wrappers/$w/build
    rm -rf "$B"; mkdir -p "$B"
    (cd "$B" && bash ../../../scripts/conf_wrapper && make && make clean)
done

msg "Collecting into $DIST"
rm -rf "$DIST"; mkdir -p "$DIST/win9x" "$DIST/winnt" "$DIST/game-dir"
F=$REPO/wrappers/3dfx/build
M=$REPO/wrappers/mesa/build
# Windows 9x/ME
cp "$F"/fxmemmap.vxd "$F"/glide.dll "$F"/glide2x.dll "$F"/glide3x.dll "$DIST/win9x/"
# Windows 2000/XP
cp "$F"/fxptl.sys "$F"/instdrv.exe "$F"/glide.dll "$F"/glide2x.dll "$F"/glide3x.dll "$DIST/winnt/"
# OpenGL wrapper: per game, next to the game's .exe
cp "$M"/opengl32.dll "$DIST/game-dir/"
[ -f "$M"/wglinfo.exe ] && cp "$M"/wglinfo.exe "$DIST/game-dir/"
# Optional DOS wrappers
for f in "$F"/glide2x.ovl "$F"/*.dxe; do [ -f "$f" ] && mkdir -p "$DIST/dos" && cp "$f" "$DIST/dos/"; done

cat > "$DIST/README.txt" <<EOF
qemu-3dfx guest wrappers, commit $REV
Use only with a QEMU built from the same commit ("featuring qemu-3dfx@$REV").

Source code: $(git -C "$REPO" remote get-url origin 2>/dev/null || echo "this repository")
commit $(git -C "$REPO" rev-parse HEAD), folder wrappers.
Build it with scripts/build-wrappers.sh. License: LICENSE.TXT

Windows 95/98/ME   (win9x\\)
  FXMEMMAP.VXD                         -> C:\\WINDOWS\\SYSTEM
  GLIDE.DLL, GLIDE2X.DLL, GLIDE3X.DLL  -> C:\\WINDOWS\\SYSTEM
  (DOS games: GLIDE2X.OVL from dos\\ -> C:\\WINDOWS, if present)

Windows 2000/XP    (winnt\\)
  FXPTL.SYS                            -> %SystemRoot%\\system32\\drivers
  GLIDE.DLL, GLIDE2X.DLL, GLIDE3X.DLL  -> %SystemRoot%\\system32
  run INSTDRV.EXE once as Administrator

OpenGL games       (game-dir\\)
  OPENGL32.DLL                         -> the game's own folder (next to its .exe),
                                          NOT the Windows system folder
EOF
if command -v unix2dos >/dev/null; then unix2dos -q "$DIST/README.txt"; else sed -i 's/$/\r/' "$DIST/README.txt"; fi

cp "$REPO/LICENSE" "$DIST/LICENSE.TXT"

# CD image to attach to the VM: -drive id=cd,if=none,media=cdrom,file=<iso> -device scsi-cd,drive=cd
ISO=$DIST.iso
MKISO=$(command -v xorriso || command -v genisoimage || command -v mkisofs || true)
if [ -n "$MKISO" ]; then
    case $MKISO in *xorriso) MKISO="$MKISO -as mkisofs" ;; esac
    $MKISO -quiet -J -r -V "QEMU3DFX_$REV" -o "$ISO" "$DIST" && msg "CD image: $ISO"
else
    echo "(no xorriso/genisoimage: skipping $ISO)"
fi

msg "Done: $DIST"
find "$DIST" -type f | sort
