# Building the original Spectranet Flash image

Project140 uses the original **spectrumero/spectranet R1002.1** firmware sources as a pinned Git submodule:

- Source: https://github.com/spectrumero/spectranet
- Revision: R1002.1 (commit `3aff96579df433ffffd66ef807a44bc83d932ad3`)
- Upstream build instructions: `tools/spectranet-src/README.TXT`

## Requirements

Windows 10/11 with WSL2 and an Ubuntu distribution. In the WSL Ubuntu terminal, install:

```sh
sudo apt update
sudo apt install -y build-essential make perl python3 binutils-z80
```

The upstream project uses GNU Z80 COFF tools (`z80-unknown-coff-as`, `z80-unknown-coff-ld`, `z80-unknown-coff-ar`, and `z80-unknown-coff-ranlib`). MSVC is not used to assemble the Z80 firmware.

## Build

From Windows, run:

```bat
tools\Build-Spectranet-ROM.bat
```

The batch file initializes the pinned submodule, checks the WSL toolchain, builds the upstream project, and writes:

```
x32\spectranet.rom
```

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

The build script rejects page outputs that exceed their assigned regions. It does not modify the Spectranet emulator implementation, the test TRD, or `emul.ini`. The generated `x32\spectranet.rom` is already ignored by the repository's `.gitignore`.
