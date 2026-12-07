# Unreal Speccy unofficial mirror (from http://dlcorp.nedopc.com/viewtopic.php?f=27&t=1525)

Current version: 0.39.0


## Spectranet development

The Spectranet device is disabled by default. To enable the current hardware-mapping implementation, add this section to `x32/emul.ini`:

```ini
[SPECTRANET]
Enabled=1
FlashImage=spectranet.rom
```

Place the raw 128 KiB Spectranet Flash dump at `x32/spectranet.rom` (or set another path in `FlashImage`). The emulator maps the fixed boot Flash page, the two 4 KiB CPLD paging windows, fixed SRAM, and the W5100 physical memory windows. The W5100 register block, per-socket register windows, 2 KiB TX/RX rings, and nonblocking TCP/UDP transport through Windows Sockets are now implemented. TCP connect/listen/accept/send/receive and UDP send/receive are serviced once per emulated frame. The fixed CALL trap (3FF8-3FFF), page-out trap (007C), and programmable execution trap are connected to the Z80 M1/NMI path. Flash programming/erase commands and some CPLD status/timing details remain under development. The W5100 currently uses a fixed 2 KiB TX and RX buffer per socket; advanced W5100 features (interrupt timing, IPRAW/MACRAW, PPPoE, configurable buffer allocation, and complete timeout/retry behavior) are not yet implemented.
