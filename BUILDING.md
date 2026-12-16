# Building QEMU with qemu-3dfx

This fork builds current QEMU releases with the Glide/MESA pass-through devices
using one script, `scripts/build-qemu.sh`, on every host. CI runs the same script.

| Host            | Status   | Shell                          |
|-----------------|----------|--------------------------------|
| Windows x64     | working  | MSYS2 **UCRT64** (QEMU), **MINGW32** (guest wrappers) |
| Linux x64       | planned  | bash                           |
| macOS arm64     | planned  | bash (Homebrew)                |

## How the pieces fit

1. QEMU source is cloned at tag `v<version>`.
2. `qemu-0/hw/3dfx` and `qemu-1/hw/mesa` are copied into it.
3. The patch for that QEMU major.minor is applied (`00-qemu111x-mesa-glide.patch`
   for 11.1.x, `00-qemu92x-…` for 9.2.x, …).
   Then every fix in `patches/qemu/` (general QEMU bug fixes, not 3dfx specific)
   is applied; one that no longer applies (merged upstream) is skipped.
4. `scripts/sign_commit` stamps **this repo's short commit id** into QEMU.
5. QEMU is configured, built and installed into `dist/`.
6. On Windows the host OpenGLide DLLs (`libglide2x.dll`, `libglide3x.dll`,
   from [qemu-xtra](https://github.com/kjliew/qemu-xtra)) are built and copied next
   to QEMU, together with every MSYS2 runtime DLL QEMU needs.

### About the commit stamp

The guest wrappers (GLIDE*.DLL, OPENGL32.DLL, …) carry the same commit id, and the
host refuses wrappers from a different commit. **Build host QEMU and guest
wrappers from the same commit of this repo.** Commit before building, or the stamp
names the last commit, not your local edits.

## Windows x64

1. Install [MSYS2](https://www.msys2.org) (`winget install MSYS2.MSYS2`), open
   **MSYS2 UCRT64**, then install the toolchain and libraries:

   ```sh
   pacman -Syu   # twice if it asks to restart
   pacman -S --needed git make patch diffutils perl $(printf 'mingw-w64-ucrt-x86_64-%s ' \
     toolchain meson ninja python python-distlib pkgconf autotools \
     glib2 pixman SDL2 SDL2_image libslirp zstd zlib libpng libjpeg-turbo \
     capstone dtc libepoxy libusb usbredir lzo2 snappy libssh gnutls curl)
   ```

2. Clone with LF line endings (Git for Windows converts to CRLF by default):

   ```sh
   git clone -c core.autocrlf=false https://github.com/fkpn/qemu-3dfx.git
   cd qemu-3dfx
   bash scripts/build-qemu.sh            # default QEMU version
   bash scripts/build-qemu.sh 11.1.4     # or name one
   ```

3. The result is in `dist/qemu-<version>-3dfx-windows-x86_64/`, self-contained (it
   runs without MSYS2 on PATH). Run `qemu-system-x86_64.exe --version`; the last
   line names the qemu-3dfx commit.

   Use **`qemu-system-x86_64.exe`** with `-accel whpx`: upstream QEMU builds WHPX
   only into the x86_64 target, and it runs 32-bit Win9x/XP guests just as well.
   WHPX needs the Windows feature *Windows Hypervisor Platform* enabled.

GitHub Actions (`.github/workflows/build-windows.yml`) builds the same thing on
every push and uploads it as an artifact. *Actions → Build Windows x64 → Run
workflow* builds another QEMU version on demand.

## Guest wrappers (Windows 9x/2000/XP VMs)

`scripts/build-wrappers.sh` builds GLIDE*.DLL, FXMEMMAP.VXD, FXPTL.SYS and
OPENGL32.DLL into `dist/wrappers-<commit>/` plus a CD image
`dist/wrappers-<commit>.iso` with a README on where each file goes.

- **Windows:** MSYS2 **MINGW32** shell (MSYS2 still ships the 32-bit compiler; only
  `gendef` must come from UCRT64):

  ```sh
  pacman -S --needed mingw-w64-i686-gcc mingw-w64-i686-binutils \
    mingw-w64-ucrt-x86_64-tools vim perl xorriso
  bash scripts/build-wrappers.sh
  ```

- **Linux:** `apt install gcc-mingw-w64-i686 binutils-mingw-w64-i686 mingw-w64-tools xxd xorriso`,
  then the same command. CI does this and uploads the wrappers next to QEMU.

Attach the ISO to the VM, e.g. `-drive id=cd,if=none,media=cdrom,file=wrappers-<commit>.iso -device scsi-cd,drive=cd`.

## WineD3D (Direct3D/DirectDraw in Windows 9x/XP guests)

`scripts/build-wined3d.sh` builds Wine's `ddraw/d3d8/d3d9/wined3d` DLLs with the
qemu-3dfx hooks from source, using
[startergo/wined3d-windows](https://github.com/startergo/wined3d-windows) at a pinned
commit, fetched from [our fork](https://github.com/fkpn/wined3d-windows) so that it
stays available, plus the fixes in `patches/wined3d/` (it uses [crag-hack/wine9x](https://github.com/crag-hack/wine9x) as its
`wine9x-support` submodule). Run it from MSYS2 **MINGW32**:

```sh
bash scripts/build-wined3d.sh --pin-toolchain 6.0.4 8.0.2
```

`--pin-toolchain` installs GCC 14.2 / CRT 12.0, which the DLLs are validated with
on Win98. That downgrades the MINGW32 gcc (restore with `pacman -Syu`), so CI is
the easier way: it builds Wine 1.8.7 to 11.0 in parallel, and the
`qemu-3dfx-guest-iso-<sha>` artifact has the guest wrappers and every WineD3D version
on one CD image, with install notes in `WINED3D\README.TXT`.

These builds do not announce themselves to the host the way kjliew's closed WineD3D
builds do, so the host-side hash check (`ATTEST_IV` in `qemu-1/hw/mesa/mesagl_pfn.h`),
which refuses GL contexts to six specific closed builds, does not affect them.

## Publishing binaries

Anyone who gets the binaries is entitled to their source (GPL for QEMU, LGPL for
Wine). Set `SOURCE_DIR` when running `build-qemu.sh` or `build-wined3d.sh`, and
`scripts/source-bundle.sh` collects it there: the release archives, our changes and
the build scripts. CI does this on every run and uploads the `source-*` artifacts.
Publish them together with the binaries.

## Moving to a new QEMU release

```sh
bash scripts/build-qemu.sh 11.2.0      # fails if no 00-qemu112x patch exists
QEMU_PATCH=$PWD/00-qemu111x-mesa-glide.patch bash scripts/build-qemu.sh 11.2.0
```

If the old patch still applies, copy it to the new name and commit. Otherwise fix
the rejected hunks in `_work/qemu-<version>` and regenerate:

```sh
cd _work/qemu-<version>
git diff --src-prefix=../orig/qemu-<version>/ --dst-prefix=./ > ../../00-qemuNNNx-mesa-glide.patch
```

(`git diff` leaves out the untracked `hw/3dfx` and `hw/mesa` overlays, which is
intended: they live in `qemu-0/` and `qemu-1/`.)

## Keeping up with upstream qemu-3dfx

```sh
git fetch upstream
git merge upstream/master
```
