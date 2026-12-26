"""Verify a pinned RV32 Linux Image and generate the M6 flattened device tree.

Use an external output directory. The guest loader must load the same initrd
whose exact byte count is used here. The raw kernel stays outside the repo.
"""

import argparse
from hashlib import sha256
from pathlib import Path
from struct import pack
from urllib.request import urlopen


IMAGE_URL = (
    "https://raw.githubusercontent.com/bane9/RISCVBox/"
    "8ccc4da0b7c44c4365a5640f34b1e585fae79944/linux/prebuilt/Image"
)
IMAGE_SIZE = 6_118_088
IMAGE_SHA256 = "9feee94f9fbb3f9a761485fb982c78977594d9c0db8b0b411b5677dfb5efc325"
RAM, RAM_SIZE = 0x80000000, 128 << 20
KERNEL, INITRD, DTB = 0x80400000, 0x86000000, 0x87F00000
UART = 0x10000000
BOOTARGS = "earlycon=uart8250,mmio,0x10000000 console=ttyS0,115200 rdinit=/init"


def cells(*values):
    return pack(f">{len(values)}I", *values)


def string(value):
    return value.encode("ascii") + b"\0"


def padded(data):
    return data + bytes(-len(data) % 4)


def board_dtb(initrd_size: int) -> bytes:
    """Emit an FDT v17 blob with one hart, a polled UART and SBI timekeeping."""
    if not 0 < initrd_size <= DTB - INITRD:
        raise ValueError(f"initrd must be 1 to {DTB - INITRD} bytes")

    # Ordered tree of (node name, properties, children). All cells big endian.
    uart_path = f"serial@{UART:x}"
    tree = ("", {
        "#address-cells": cells(1), "#size-cells": cells(1),
        "compatible": string("ai-for-chips,m6"), "model": string("AI for chips M6"),
    }, [
        ("aliases", {"serial0": string(f"/soc/{uart_path}")}, []),
        ("chosen", {
            "stdout-path": string("serial0:115200n8"), "bootargs": string(BOOTARGS),
            "linux,initrd-start": cells(INITRD), "linux,initrd-end": cells(INITRD + initrd_size),
        }, []),
        (f"memory@{RAM:x}", {"device_type": string("memory"), "reg": cells(RAM, RAM_SIZE)}, []),
        ("reserved-memory", {
            "#address-cells": cells(1), "#size-cells": cells(1), "ranges": b"",
        }, [
            (f"firmware@{RAM:x}", {"reg": cells(RAM, KERNEL - RAM), "no-map": b""}, []),
        ]),
        ("cpus", {
            "#address-cells": cells(1), "#size-cells": cells(0),
            "timebase-frequency": cells(1_000_000),
        }, [
            ("cpu@0", {
                "device_type": string("cpu"), "reg": cells(0), "status": string("okay"),
                "compatible": string("riscv"), "riscv,isa": string("rv32imac"),
                "mmu-type": string("riscv,sv32"),
            }, [
                ("interrupt-controller", {
                    "compatible": string("riscv,cpu-intc"), "interrupt-controller": b"",
                    "#interrupt-cells": cells(1), "#address-cells": cells(0), "phandle": cells(1),
                }, []),
            ]),
        ]),
        ("soc", {
            "compatible": string("simple-bus"), "#address-cells": cells(1),
            "#size-cells": cells(1), "ranges": b"",
        }, [
            (uart_path, {
                "compatible": string("ns16550a"), "reg": cells(UART, 0x100),
                "clock-frequency": cells(3_686_400), "reg-io-width": cells(1),
            }, []),
        ]),
    ])

    names = bytearray()
    offsets = {}
    structure = bytearray()

    def node(name, props, children):
        structure.extend(cells(1) + padded(string(name)))  # FDT_BEGIN_NODE
        for key, value in props.items():
            if key not in offsets:
                offsets[key] = len(names)
                names.extend(string(key))
            structure.extend(cells(3, len(value), offsets[key]) + padded(value))  # FDT_PROP
        for child in children:
            node(*child)
        structure.extend(cells(2))  # FDT_END_NODE

    node(*tree)
    structure.extend(cells(9))  # FDT_END
    reserve_map = bytes(16)  # Null terminator. Firmware uses /reserved-memory.
    struct_offset = 40 + len(reserve_map)
    strings_offset = struct_offset + len(structure)
    total = strings_offset + len(names)
    header = cells(0xD00DFEED, total, struct_offset, strings_offset, 40, 17, 16, 0,
                   len(names), len(structure))
    return header + reserve_map + structure + names


def prepare(directory: Path, initrd_size: int, offline: bool = False):
    dtb = board_dtb(initrd_size)
    image = directory / "Image"
    cached = image.exists()
    if not cached and offline:
        raise FileNotFoundError(f"{image} missing in offline mode")
    with (image.open("rb") if cached else urlopen(IMAGE_URL, timeout=120)) as f:
        data = f.read(IMAGE_SIZE + 1)
    digest = sha256(data).hexdigest()
    if len(data) != IMAGE_SIZE or digest != IMAGE_SHA256:
        raise ValueError(f"{image}: expected {IMAGE_SIZE} bytes, SHA-256 {IMAGE_SHA256}, "
                         f"got {len(data)} bytes, SHA-256 {digest}")
    if not cached:
        directory.mkdir(parents=True, exist_ok=True)
        with image.open("xb") as f:
            f.write(data)
    board = directory / "board.dtb"
    board.write_bytes(dtb)
    print(f"{image}  {len(data)} bytes  SHA-256 {digest}")
    print(f"{board}  {len(dtb)} bytes  SHA-256 {sha256(dtb).hexdigest()}")
    print(f"Image {KERNEL:#x}  DTB {DTB:#x}  initrd [{INITRD:#x}, {INITRD + initrd_size:#x})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="external Image and board.dtb directory")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--initrd", type=Path, help="read the exact size of this external initramfs")
    group.add_argument("--initrd-size", type=lambda n: int(n, 0), help="length in bytes (decimal or 0x...)")
    parser.add_argument("--offline", action="store_true", help="require an existing verified Image")
    args = parser.parse_args()
    try:
        length = args.initrd.stat().st_size if args.initrd is not None else args.initrd_size
        prepare(args.directory, length, args.offline)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"m6_image: {exc}\n")
