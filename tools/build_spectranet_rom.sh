#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
SOURCE_DIR="$PROJECT_ROOT/tools/spectranet-src"
OUTPUT_DIR="$PROJECT_ROOT/x32"
OUTPUT_FILE="$OUTPUT_DIR/spectranet.rom"

if [[ ! -f "$SOURCE_DIR/rom/Makefile" || ! -f "$SOURCE_DIR/installer/baseinst.asm" ]]; then
    echo "ERROR: original Spectranet source submodule is missing." >&2
    echo "Initialize it with: git submodule update --init --recursive -- tools/spectranet-src" >&2
    exit 1
fi

for tool in make perl python3 z80-unknown-coff-as z80-unknown-coff-ld z80-unknown-coff-ar z80-unknown-coff-ranlib; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required build tool not found: $tool" >&2
        echo "The original firmware requires GNU Z80 COFF binutils and a POSIX-like shell." >&2
        exit 1
    fi
done

echo "[1/3] Cleaning original Spectranet build outputs..."
make -C "$SOURCE_DIR" clean

echo "[2/3] Building original Spectranet firmware and modules..."
# Keep the upstream make invocation serial: generated symbol includes are
# consumed by later ROM pages and the original makefiles were not designed
# around aggressive parallel builds.
make -C "$SOURCE_DIR"

echo "[3/4] Building the Project140 ROM-resident HTTP viewer module..."
make -C "$PROJECT_ROOT/tools/spectranet-http" clean all

echo "[4/4] Packing the firmware, required modules and BASIC-mount config..."
python3 - "$SOURCE_DIR" "$OUTPUT_FILE" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1])
output = Path(sys.argv[2])
page_size = 0x1000
flash_size = 0x20000
image = bytearray([0xFF]) * flash_size

def place(relative_path: str, offset: int, maximum: int, label: str | None = None) -> bytes:
    path = source / relative_path
    if not path.is_file():
        raise SystemExit(f"ERROR: missing build output: {path}")
    data = path.read_bytes()
    if not data:
        raise SystemExit(f"ERROR: empty build output: {path}")
    if len(data) > maximum:
        raise SystemExit(
            f"ERROR: {relative_path} is {len(data):#x} bytes; maximum allowed is {maximum:#x}"
        )
    image[offset:offset + len(data)] = data
    print(f"  {(label or relative_path):24s} -> Flash {offset:#06x}, {len(data):#06x} bytes")
    return data

def place_module(relative_path: str, offset: int, expected_id: int, name: str) -> None:
    data = place(relative_path, offset, page_size, name)
    if len(data) < 6 or data[0] != 0xAA or data[1] != expected_id:
        raise SystemExit(
            f"ERROR: {name} has an invalid module header "
            f"(expected AA {expected_id:02X}, got {data[:2].hex(' ').upper()})"
        )
    init_vector = data[2] | (data[3] << 8)
    if init_vector == 0xFFFF:
        raise SystemExit(f"ERROR: {name} has no initialization vector")

# Match the upstream installer/baseinst.asm layout for the four core pages.
place("rom/page0.bin", 0x0000, page_size)
place("rom/page1.bin", 0x1000, page_size)
place("rom/page2.bin", 0x2000, page_size)
page3 = place("rom/page3.bin", 0x3000, 0x0F00)
place("rom/jumptable.bin", 0x3F00, 0x0100)

if len(page3) < 6 or page3[0] != 0xAA or page3[1] != 0xFA:
    raise SystemExit("ERROR: core page 3 does not contain the expected TNFS module header")
if (page3[2] | (page3[3] << 8)) == 0xFFFF:
    raise SystemExit("ERROR: core TNFS module has no initialization vector")

# The original reset code scans module slots 02-1E. The standard firmware
# modules are not part of page0-page3 and must be installed separately.
# CONFIG is needed by automount; BASEXT supplies BASIC commands and F_boot.
place_module("modules/config/config.module", 0x4000, 0xFE, "CONFIG module (page 04)")
place_module("modules/basext/basext.module", 0x5000, 0xFD, "BASEXT module (page 05)")
place_module("../spectranet-http/httpview.module", 0x6000, 0xFC, "HTTP viewer module (page 06)")

# Build the original configuration-module section used by %fsconfig:
#   section 01FF, byte item 81 = autoboot disabled.
# The local TR-DOS BOOT.B program issues %mount, so filesystem 0 must
# remain unmounted until the BASIC program runs.
# CONFIG_BASE_ADDR is 1000h while flash page 1F is mapped, so this data
# occupies physical offsets 1F000h-1FEFFh. The network settings occupy
# the final 100h bytes (1FF00h-1FFFFh) and are left untouched.
items = bytes([0x81, 0x00])
section = bytes([0xFF, 0x01]) + len(items).to_bytes(2, "little") + items
terminator_offset = 2 + len(section)
if terminator_offset + 2 > 0x0F00:
    raise SystemExit("ERROR: BASIC mount configuration exceeds the Flash config area")

config = bytearray([0xFF]) * 0x0F00
config[0:2] = terminator_offset.to_bytes(2, "little")
config[2:2 + len(section)] = section
config[terminator_offset:terminator_offset + 2] = b"\xFF\xFF"
image[0x1F000:0x1FF00] = config

# Verify the serialized configuration before publishing the image.
assert int.from_bytes(image[0x1F000:0x1F002], "little") == terminator_offset
assert image[0x1F002:0x1F004] == b"\xFF\x01"
assert int.from_bytes(image[0x1F004:0x1F006], "little") == len(items)
assert image[0x1F006:0x1F006 + len(items)] == items
# Guard the intended startup mode: no preset TNFS URL and ROM autoboot off.
assert items == bytes([0x81, 0x00])
assert image[0x1F006] == 0x81 and image[0x1F007] == 0x00
assert image[0x1F000 + terminator_offset:0x1F002 + terminator_offset] == b"\xFF\xFF"

output.parent.mkdir(parents=True, exist_ok=True)
output.write_bytes(image)
if output.stat().st_size != flash_size:
    raise SystemExit("ERROR: final Flash image has an unexpected size")

print("  TNFS BASIC mount         -> filesystem 0 left unmounted; BOOT.B runs %mount")
print(f"Created: {output}")
print(f"Size: {output.stat().st_size} bytes (128 KiB)")
print("Flash pages 04/05/06 contain CONFIG, BASEXT and HTTP viewer; remaining unused pages are 0xFF.")
PY

echo "Spectranet Flash image is ready: $OUTPUT_FILE"
echo "Configured: filesystem 0 is mounted by BOOT.B; ROM autoboot = OFF"

# Validate the final packed image with the same inspector used by developers.
python3 "$PROJECT_ROOT/tools/spectranet/inspect_flash.py" "$OUTPUT_FILE"
