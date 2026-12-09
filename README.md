# Unreal Speccy unofficial mirror (from http://dlcorp.nedopc.com/viewtopic.php?f=27&t=1525)

Current version: 0.39.0


## Spectranet TNFS browser and smoke test

The preferred interactive browser is the existing public-domain [zx.star.is TNFS browser](https://github.com/r-lyeh/zx.star.is), not the in-repository BASIC menu prototype. Build its launcher disk with `tools\\z80\\build_spectranet_zxstar_trd.bat`. The output is `build\\spectranet-zxstar\\SpectranetZXStar.TRD`; it autostarts by mounting `tnfs://zx.star.is/`, loading the server-provided `boot.zx` with `%load ""`, and running it. To boot this disk, change `[AUTOLOAD]` `diskA` in `x32\\emul.ini` to:

```ini
diskA=..\\build\\spectranet-zxstar\\SpectranetZXStar.TRD
```

The browser supports keyboard navigation, directory browsing, and launching supported TAP/SNA/BASIC content. The first boot requires working DNS and TNFS UDP connectivity.

The known-good Mill Hill connectivity smoke test remains available separately: run `tools\\z80\\build_spectranet_connect_trd.bat` to create `build\\spectranet-connect\\SpectranetConnect.TRD`. Its `BOOT.B` mounts `tnfs://tnfs.millhill.org`, lists the root with `%cat`, then loads and runs the server's `boot.zx`. This was the previously tested endpoint and should be used to distinguish general TNFS transport regressions from issues specific to the zx.star.is browser server.



An alternate public TNFS site is available at [tnfs.markround.com](https://tnfs.markround.com/docs/getting-started/). Build its independent launcher with `tools\\z80\\build_spectranet_markround_trd.bat`; the image is `build\\spectranet-markround\\SpectranetMarkround.TRD`. It mounts `tnfs://tnfs.markround.com/` and loads the site's `boot.zx`. To test it, temporarily set `diskA=..\\build\\spectranet-markround\\SpectranetMarkround.TRD` in `x32\\emul.ini`. This is a separate image and does not change the default autoload disk or the Mill Hill smoke test. The Markround site's setup guide documents adding `tnfs.markround.com` as a Spectranet filesystem and enabling autoboot.

Current diagnostic note: the latest zx.star.is test received a DNS NOERROR/NODATA response (no A record), so no TNFS mount packet followed. Keep the zx.star.is image for later retesting; use the Markround image as the next alternate-server check.

The homemade `SPECTRANET_BROWSER.asm` / `SPECTRANET_BROWSER.bas` disk is retained as an experimental prototype; it is not the recommended browser path.

The Spectranet Flash image deliberately leaves filesystem 0 unmounted and ROM autoboot disabled: the BASIC autostart owns the connection and starts the TNFS session once.

## Spectranet test TR-DOS image

Run `tools\\z80\\build_spectranet_test_trd.bat` to assemble the starter Z80 test program with the repository copy of `tools\\sjasmplus.exe`. It creates `build\\spectranet-test\\SpectranetTest.TRD` with a `boot.B` autostart BASIC loader and the `SPNETTST.C` program. The loader starts the program at 8000h. The generated listing and symbol map are saved alongside the TRD image.

## Spectranet development

The supplied `x32/emul.ini` enables the Spectranet board and its network connection. Set `Enabled=0` in its `[SPECTRANET]` section to disable the board:

```ini
[SPECTRANET]
Enabled=1
; 1 = connected, 0 = disconnected
NetworkEnabled=1
FlashImage=spectranet.rom
FlashChip=SST39SF010A
```

Set `NetworkEnabled=0` to disconnect the emulated W5100 network card while keeping the Spectranet board, Flash and SRAM available. With the card disconnected, W5100 registers and buffer pages read as `FF` and ignore writes. The default `x32/emul.ini` keeps the Spectranet board enabled (`Enabled=1`) and the network connected (`NetworkEnabled=1`).

Place the raw 128 KiB Spectranet Flash dump at `x32/spectranet.rom` (or set another path in `FlashImage`). The emulator maps the fixed boot Flash page, the two 4 KiB CPLD paging windows, fixed SRAM, and the W5100 physical memory windows. The W5100 register block, per-socket register windows, 2 KiB TX/RX rings, and nonblocking TCP/UDP transport through Windows Sockets are implemented. TCP connect/listen/accept/send/receive and UDP send/receive are serviced once per emulated frame. The fixed CALL trap (3FF8-3FFF), page-out trap (007C), and programmable execution trap are connected to the Z80 M1/NMI path. The Flash model implements JEDEC unlock, byte programming, sector erase, chip erase, and software ID mode. `SST39SF010A` is the default model used by the Issue 3 PCB and has 4 KiB sectors; set `FlashChip=AM29F010` for the original schematic's AMD device with 16 KiB sectors. Flash modifications are written back to the configured image when the emulator exits. Program and erase operations currently complete immediately; real-chip busy/polling timing is not yet modelled. The W5100 currently uses a fixed 2 KiB TX and RX buffer per socket. Socket interrupt flags are latched in `Sn_IR`, the common `IR` socket summary bits follow the socket flags, and `IMR`, `RTR` and `RCR` use the W5100 register defaults. UDP receive entries include the W5100 8-byte source-IP/source-port/payload-length header, and this header is included in `Sn_RX_RSR` and the RX read/write pointers. `SEND_KEEP` does not transmit TX-buffer bytes: it requests a host TCP keepalive probe through Winsock `SIO_KEEPALIVE_VALS`; its timeout is necessarily an approximation governed by Windows TCP keepalive behavior. The configured retry interval/count currently bound the nonblocking TCP CONNECT and graceful DISCON waits. TCP peer FIN is represented as `CLOSE_WAIT`, and local shutdown uses `FIN_WAIT`; packet-level retransmission and SEND timeout behavior are not reproduced. The physical W5100 `/INT` to CPLD interrupt-enable path is not yet wired into the emulator. IPRAW/MACRAW, PPPoE and dynamic buffer allocation are also not implemented.
