# Unreal Speccy unofficial mirror (from http://dlcorp.nedopc.com/viewtopic.php?f=27&t=1525)

Current version: 0.39.0


## Spectranet TNFS autostart

Run `tools\\z80\\build_spectranet_connect_trd.bat` to create `build\\spectranet-connect\\SpectranetConnect.TRD`. The disk contains an autostart `BOOT.B` and a copy named `CONNECT.B`. On startup the BASIC loader runs:

```basic
%mount 0,"tnfs://tnfs.millhill.org"
%cat
```

The mount command uses the complete TNFS URL form (including `tnfs://`). The Mill Hill endpoint answers the TNFS MOUNT request. After a successful mount, BASEXT `%cat` lists the remote root directory; the loader then executes `%load ""`, the Spectranet ROM's documented shorthand for loading `boot.zx`, followed by BASIC `RUN`. This starts the server-provided BASIC boot program. Build the interactive browser disk with `tools\\z80\\build_spectranet_browser_trd.bat`. It creates `build\\spectranet-browser\\SpectranetBrowser.TRD` with an autostart `BOOT.B` and a `BROWSER.B` copy. The menu supports directory changes (`%cd`), BASIC program loading (`%load`), TAP loading (`%tapein` then `LOAD ""`), and SNA snapshot loading (`%loadsnap`). Loading a BASIC program or snapshot transfers control away from the menu; returning to the browser after launching another program is not implemented yet. The known-good `SpectranetConnect.TRD` smoke-test image and its `BOOT.B` flow are unchanged.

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
