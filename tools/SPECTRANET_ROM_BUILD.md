# Building the original Spectranet Flash image

Project140 uses the original **spectrumero/spectranet R1002.1** firmware sources as a pinned Git submodule:

- Source: https://github.com/spectrumero/spectranet
- Revision: R1002.1 (commit `3aff96579df433ffffd66ef807a44bc83d932ad3`)
- Upstream build instructions: `tools/spectranet-src/README.TXT`

## Recommended build: GitHub Actions

No Linux distribution, WSL, Ubuntu, MSYS2, or Z80 toolchain needs to be installed on the development PC. The repository workflow builds the pinned upstream sources in a temporary Debian environment and publishes the ROM as an artifact.

1. Open [Build Spectranet Flash ROM](https://github.com/JTCyborg/Project140/actions/workflows/build-spectranet-rom.yml).
2. Select **Run workflow** and the `feature/spectranet` branch if a manual run is needed. A push to that branch affecting the firmware build files also starts the workflow automatically.
3. Open the completed run and download the `spectranet-rom-r1002.1` artifact.
4. Extract `spectranet.rom` into `Project140\\x32\\`.

The batch helper `tools\\Build-Spectranet-ROM.bat` checks for a complete local GNU Z80 COFF toolchain first. If it is not installed, it opens the workflow page instead of asking for WSL or Ubuntu.

## Optional local build

The upstream project supports Unix-like build environments, including Windows with Cygwin or MinGW. However, the required `z80-unknown-coff-*` tools are a separate Z80-target GNU binutils toolchain; ordinary MSVC and the standard MSYS2 binutils package do not provide them.

If a POSIX-like shell and all of the following tools are already on `PATH`, the shell script can build locally:

- `make`, `perl`, `python3`
- `z80-unknown-coff-as`, `z80-unknown-coff-ld`, `z80-unknown-coff-ar`, `z80-unknown-coff-ranlib`

Run `bash tools/build_spectranet_rom.sh` from the repository root.

## Flash image layout

The output is exactly 128 KiB (the modeled SST39SF010A capacity), initialized to erased Flash value `0xFF`. The upstream build products are packed according to the original `installer/baseinst.asm` write sequence:

| Physical Flash offset | Contents |
| ---: | --- |
| `0x0000` | `page0.bin` |
| `0x1000` | `page1.bin` |
| `0x2000` | `page2.bin` |
| `0x3000` | `page3.bin` |
| `0x3F00` | `jumptable.bin` |

The jump table is separate upstream output and is placed at physical page 3 offset `0xF00`, matching the installer's write to address `0x2F00` after selecting Flash page 3. Remaining Flash space stays erased (`0xFF`).

The build script rejects page outputs that exceed their assigned regions. It does not modify the Spectranet emulator implementation, the test TRD, or `emul.ini`. The generated `x32\\spectranet.rom` is already ignored by the repository's `.gitignore`.
