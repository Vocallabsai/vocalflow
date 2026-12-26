#!/usr/bin/env python3
"""Packs the app icon PNGs (Resources/AppIcon.iconset, drawn by the Mac app's BeeMark.swift)
into windows/VocalFlow/Assets/agentpanda.ico: one PNG-compressed entry per size (Windows Vista+).

    python3 windows/scripts/make-ico.py

Run it again after the Mac icon changes. No third-party modules needed.
"""
import pathlib
import struct

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "Resources" / "AppIcon.iconset"
OUT = ROOT / "windows" / "VocalFlow" / "Assets" / "agentpanda.ico"

# (pixel size, source file). ICO entries stop at 256 px.
SIZES = [
    (16, "icon_16x16.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_256x256.png"),
]


def png_size(data: bytes) -> tuple[int, int]:
    if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        raise ValueError("not a PNG")
    return struct.unpack(">II", data[16:24])


def main() -> None:
    images = []
    for size, name in SIZES:
        data = (SRC / name).read_bytes()
        width, height = png_size(data)
        if (width, height) != (size, size):
            raise ValueError(f"{name} is {width}x{height}, expected {size}x{size}")
        images.append((size, data))

    header = struct.pack("<HHH", 0, 1, len(images))  # reserved, type 1 = icon, count
    offset = len(header) + 16 * len(images)
    entries, blobs = b"", b""
    for size, data in images:
        dim = 0 if size >= 256 else size  # 0 means 256
        # width, height, colours, reserved, planes, bits per pixel, byte count, offset
        entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset + len(blobs))
        blobs += data

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(header + entries + blobs)
    print(f"wrote {OUT.relative_to(ROOT)} ({len(images)} sizes, {OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
