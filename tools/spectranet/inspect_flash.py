#!/usr/bin/env python3
"""Inspect a 128 KiB Spectranet Flash image without modifying it.

Reports the executable module signatures used by R1002.1 F_initroms and
the network configuration bytes consumed by F_inetinit.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import sys

FLASH_SIZE = 0x20000
PAGE_SIZE = 0x1000
MODULE_FIRST = 2
MODULE_LAST_EXCLUSIVE = 0x1F
CONFIG_PAGE = 0x1F


def ip_text(data: bytes) -> str:
    return ".".join(str(value) for value in data)


def inspect(path: Path) -> int:
    try:
        image = path.read_bytes()
    except OSError as exc:
        print(f"[ERROR] Cannot read {path}: {exc}")
        return 2

    print(f"[FLASH] {path}")
    print(f"[FLASH] Size: {len(image)} bytes (expected {FLASH_SIZE})")
    if len(image) != FLASH_SIZE:
        print("[ERROR] Flash image must be exactly 128 KiB.")
        return 2

    signatures = []
    executable = []
    print("[MODULES] R1002.1 F_initroms scan: pages 02-1E")
    for page in range(MODULE_FIRST, MODULE_LAST_EXCLUSIVE):
        start = page * PAGE_SIZE
        header = image[start:start + 10]
        if header[0] == 0xAA:
            rom_id = header[1]
            init_vector = header[2] | (header[3] << 8)
            mount_vector = header[4] | (header[5] << 8)
            module_name = {0xFA: "TNFS", 0xFE: "CONFIG"}.get(rom_id, "unknown")
            signatures.append((page, rom_id, init_vector, mount_vector))
            if (init_vector >> 8) != 0xFF:
                executable.append((page, rom_id, init_vector))
                init_state = "INIT WILL BE CALLED"
            else:
                init_state = "no init vector (not called)"
            print(
                f"  page {page:02X}: SIGNATURE AA, ID={rom_id:02X} "
                f"({module_name}), INIT={init_vector:04X}, "
                f"MOUNT={mount_vector:04X} - {init_state}"
            )
        elif all(value == 0xFF for value in header):
            print(f"  page {page:02X}: erased")
        else:
            print(
                f"  page {page:02X}: occupied/non-executable "
                f"(header={header.hex(' ').upper()})"
            )

    tnfs_pages = [page for page, rom_id, _ in executable if rom_id == 0xFA]
    if tnfs_pages:
        print(f"[RESULT] TNFS module found; init vector present on page(s): "
              f"{', '.join(f'{page:02X}' for page in tnfs_pages)}.")
    elif executable:
        print(f"[RESULT] {len(executable)} executable module(s), but no TNFS module found.")
    else:
        print("[RESULT] No executable ROM modules found in pages 02-1E.")

    config_start = CONFIG_PAGE * PAGE_SIZE + 0xF00  # CONF_RAM is 1F00h
    config = image[config_start:config_start + PAGE_SIZE]
    flags = config[0x12]
    print("[NETWORK CONFIG] page 1F, offset F00-FFF")
    print(f"  gateway : {ip_text(config[0x00:0x04])}")
    print(f"  subnet  : {ip_text(config[0x04:0x08])}")
    print(f"  MAC     : {':'.join(f'{v:02X}' for v in config[0x08:0x0E])}")
    print(f"  IP      : {ip_text(config[0x0E:0x12])}")
    print(f"  flags   : {flags:02X} (INIT_STATICIP={'set' if flags & 1 else 'clear'})")
    print(f"  hostname: {config[0x13:0x23].split(bytes([0]), 1)[0]!r}")
    print(f"  DNS 1   : {ip_text(config[0x24:0x28])}")
    print(f"  DNS 2   : {ip_text(config[0x28:0x2C])}")
    crc = config[0x0FFE:0x1000]
    print(f"  config CRC bytes: {crc.hex(' ').upper()}")

    if flags == 0xFF:
        print("[WARNING] Config page is erased: INIT_STATICIP is set, and the")
        print("          static network fields are all FF. DHCP will NOT be requested.")
    elif flags & 1:
        print("[INFO] Firmware is configured for static addressing.")
    else:
        print("[INFO] Firmware is configured to request DHCP.")

    if not tnfs_pages:
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "image",
        nargs="?",
        type=Path,
        help="Flash image path (default: x32/spectranet.rom relative to repo root)",
    )
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    image = args.image if args.image is not None else root / "x32" / "spectranet.rom"
    return inspect(image)


if __name__ == "__main__":
    sys.exit(main())
