# Building the original Spectranet Flash image

Project140 uses the original **spectrumero/spectranet R1002.1** firmware sources as a pinned Git submodule:

- Source: https://github.com/spectrumero/spectranet
- Revision: R1002.1 (commit `3aff96579df433ffffd66ef807a44bc83d932ad3`)
- Upstream build instructions: `tools/spectranet-src/README.TXT`

## Build

The recommended build is GitHub Actions. No Linux distribution, WSL, Ubuntu, MSYS2, or Z80 toolchain needs to be installed on the development PC.

1. Open [Build Spectranet Flash ROM](https://github.com/JTCyborg/Project140/actions/workflows/build-spectranet-rom.yml).
2. A push affecting the firmware build script starts the workflow automatically. You can also select **Run workflow** and `feature/spectranet`.
3. Open the completed run and download the `spectranet-rom-r1002.1` artifact.
4. Extract `spectranet.rom` into `Project140\\x32\\`, replacing the previous image.

The batch helper `tools\\Build-Spectranet-ROM.bat` checks for a complete local GNU Z80 COFF toolchain first. If it is not installed, it opens the workflow page.

## Project140 emulator image layout

The output is exactly 128 KiB (the modeled SST39SF010A capacity), initialized to erased Flash value `0xFF`.

| Physical Flash offset | Contents |
| ---: | --- |
| `0x0000` | Original ROM page 0 |
| `0x1000` | Original ROM page 1 |
| `0x2000` | Original ROM page 2 |
| `0x3000` | Original ROM page 3 and TNFS module |
| `0x3F00` | Original jump table |
| `0x4000` | Original CONFIG module (ROM ID `FE`) |
| `0x5000` | Original BASEXT module (ROM ID `FD`) |
| `0x1F000` | Filesystem configuration section |
| `0x1FF00` | Network configuration block |

The CONFIG module is required by the TNFS automounter. BASEXT provides the normal Spectranet BASIC extensions and the post-BASIC `F_boot` routine. Both are separate upstream module outputs; packing only pages 0-3 is not sufficient for Spectranet autoboot.

## BASIC-driven TNFS connection

The generated image includes the CONFIG and BASEXT modules but deliberately leaves filesystem 0 unset and ROM autoboot disabled. The local TR-DOS disk contains an autostart `BOOT.B` BASIC program. It runs the original BASEXT command:

```basic
%mount 0,"tnfs://tnfs.millhill.org"
```

The default `x32/emul.ini` starts TR-DOS and loads `build\\spectranet-connect\\SpectranetConnect.TRD` as drive A. `Run-Project140.bat` builds that disk automatically. To use another TNFS server, edit `tools/z80/SPECTRANET_CONNECT.bas` and the matching string in `tools/z80/SPECTRANET_CONNECT.asm`, then rebuild the disk.

The network configuration block at `0x1FF00` is kept as supplied by the upstream image; the emulator's W5100 network integration provides the active host-side network settings.

## Inspection

Run `Inspect-Spectranet-Flash.bat` after extracting the artifact. It checks the TNFS, CONFIG and BASEXT module headers and verifies that the ROM is configured for a manual BASIC mount (no preset URL, ROM autoboot off).

The build script rejects modules that exceed a 4 KiB page or have invalid module headers. Unused Flash pages remain filled with `0xFF`.
