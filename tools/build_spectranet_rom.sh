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

echo "[2/3] Building original Spectranet firmware and installer..."
# Keep the upstream make invocation serial: its generated symbol includes are
# consumed by later ROM pages and the original makefiles were not designed
# around aggressive parallel builds.
make -C "$SOURCE_DIR"

echo "[3/3] Packing the four firmware pages into a 128 KiB Flash image..."
python3 - "$SOURCE_DIR" "$OUTPUT_FILE" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1])
output = Path(sys.argv[2])
page_size = 0x1000
flash_size = 0x20000
image = bytearray([0xFF]) * flash_size

def place(filename: str, offset: int, maximum: int) -> None:
    path = source / "rom" / filename
    if not path.is_file():
        raise SystemExit(f"ERROR: missing build output: {path}")
    data = path.read_bytes()
    if not data:
        raise SystemExit(f"ERROR: empty build output: {path}")
    if len(data) > maximum:
        raise SystemExit(
            f"ERROR: {filename} is {len(data):#x} bytes; maximum allowed is {maximum:#x}"
        )
    image[offset:offset + len(data)] = data
    print(f"  {filename:14s} -> Flash {offset:#06x}, {len(data):#06x} bytes")

# Match the upstream installer/baseinst.asm write sequence.
place("page0.bin", 0x0000, page_size)
place("page1.bin", 0x1000, page_size)
place("page2.bin", 0x2000, page_size)
place("page3.bin", 0x3000, 0x0F00)
place("jumptable.bin", 0x3F00, 0x0100)

output.parent.mkdir(parents=True, exist_ok=True)
output.write_bytes(image)
if output.stat().st_size != flash_size:
    raise SystemExit("ERROR: final Flash image has an unexpected size")

print(f"Created: {output}")
print(f"Size: {output.stat().st_size} bytes (128 KiB)")
print("Unused Flash pages are filled with 0xFF.")
PY

echo "Spectranet Flash image is ready: $OUTPUT_FILE"
