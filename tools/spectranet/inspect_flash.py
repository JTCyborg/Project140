#!/usr/bin/env python3
"""Inspect a 128 KiB Spectranet Flash image and its BASIC-mount setup."""
from __future__ import annotations

import argparse
from pathlib import Path
import sys

FLASH_SIZE = 0x20000
PAGE_SIZE = 0x1000
MODULE_FIRST = 2
MODULE_LAST_EXCLUSIVE = 0x1F
CONFIG_DATA_OFFSET = 0x1F000
NETWORK_CONFIG_OFFSET = 0x1FF00

MODULE_NAMES = {
    0x01: "utility/data",
    0xFA: "TNFS",
    0xFD: "BASEXT",
    0xFE: "CONFIG",
}


def ip_text(data: bytes) -> str:
    return ".".join(str(value) for value in data)


def parse_fs_config(data: bytes) -> tuple[str | None, int | None, str | None]:
    """Return filesystem-0 URL, autoboot byte and any parse error."""
    if len(data) != 0x0F00:
        return None, None, "wrong configuration-area size"

    total = int.from_bytes(data[0:2], "little")
    if total == 0xFFFF or total < 2:
        return None, None, "configuration section is empty"
    if total + 2 > len(data):
        return None, None, f"configuration size {total:#x} is out of range"

    sections: dict[int, bytes] = {}
    pos = 2
    terminated = False
    while pos + 2 <= len(data):
        section_id = int.from_bytes(data[pos:pos + 2], "little")
        if section_id == 0xFFFF:
            terminated = True
            break
        if pos + 4 > total:
            return None, None, "truncated section header"
        section_size = int.from_bytes(data[pos + 2:pos + 4], "little")
        start = pos + 4
        end = start + section_size
        if end > total:
            return None, None, f"section {section_id:04X} exceeds configuration size"
        sections[section_id] = data[start:end]
        pos = end

    if not terminated or pos != total:
        return None, None, "missing or misplaced configuration terminator"

    section = sections.get(0x01FF)
    if section is None:
        return None, None, "filesystem configuration section 01FF is absent"

    url: str | None = None
    autoboot: int | None = None
    pos = 0
    while pos < len(section):
        item_id = section[pos]
        pos += 1
        if (item_id & 0x80) == 0:  # null-terminated string
            end = section.find(bytes([0]), pos)
            if end < 0:
                return None, None, "unterminated string item"
            value = section[pos:end].decode("ascii", errors="replace")
            if item_id == 0x00:
                url = value
            pos = end + 1
        elif (item_id & 0x40) == 0:  # one-byte item
            if pos >= len(section):
                return None, None, "truncated byte item"
            value = section[pos]
            if item_id == 0x81:
                autoboot = value
            pos += 1
        else:  # two-byte item
            if pos + 2 > len(section):
                return None, None, "truncated word item"
            pos += 2

    return url, autoboot, None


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

    modules: dict[int, int] = {}
    print("[MODULES] R1002.1 F_initroms scan: pages 02-1E")
    for page in range(MODULE_FIRST, MODULE_LAST_EXCLUSIVE):
        start = page * PAGE_SIZE
        header = image[start:start + 10]
        if header[0] == 0xAA:
            rom_id = header[1]
            init_vector = header[2] | (header[3] << 8)
            mount_vector = header[4] | (header[5] << 8)
            name = MODULE_NAMES.get(rom_id, "unknown")
            if init_vector != 0xFFFF:
                modules[rom_id] = page
                init_state = "INIT WILL BE CALLED"
            else:
                init_state = "no init vector (not called)"
            print(
                f"  page {page:02X}: ID={rom_id:02X} ({name}), "
                f"INIT={init_vector:04X}, MOUNT={mount_vector:04X} - {init_state}"
            )
        elif all(value == 0xFF for value in header):
            continue
        else:
            print(
                f"  page {page:02X}: occupied/non-executable "
                f"(header={header.hex(' ').upper()})"
            )

    required = {0xFA: "TNFS", 0xFE: "CONFIG", 0xFD: "BASEXT"}
    missing = [name for rom_id, name in required.items() if rom_id not in modules]
    if missing:
        print("[ERROR] Required module(s) missing: " + ", ".join(missing))
    else:
        print("[OK] TNFS, CONFIG and BASEXT modules all have initialization vectors.")

    fs_area = image[CONFIG_DATA_OFFSET:NETWORK_CONFIG_OFFSET]
    url, autoboot, config_error = parse_fs_config(fs_area)
    print("[FILESYSTEM CONFIG] Flash page 1F, offsets 000-EEF")
    if config_error:
        print(f"  [ERROR] {config_error}")
    else:
        print(f"  filesystem 0: {url or '<unset; BASIC program mounts it>'}")
        print(f"  ROM autoboot : {'ON' if autoboot else 'OFF' if autoboot == 0 else '<unset>'}")

    config = image[NETWORK_CONFIG_OFFSET:NETWORK_CONFIG_OFFSET + 0x100]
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
    print(f"  config CRC bytes: {config[0xFE:0x100].hex(' ').upper()}")

    if flags == 0xFF:
        print("[WARNING] Network config is erased; INIT_STATICIP appears set.")
    elif flags & 1:
        print("[INFO] Firmware is configured for static addressing.")
    else:
        print("[INFO] Firmware is configured to request DHCP.")

    if missing or config_error or url is not None or autoboot != 0:
        print("[ERROR] Expected manual BASIC mount mode: no preset URL and ROM autoboot OFF.")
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
