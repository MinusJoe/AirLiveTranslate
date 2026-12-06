#!/usr/bin/env python3
"""Render AirLive's two overlapping caption bubbles for SpringBoard and the header."""
from pathlib import Path
import json
import math
import struct
import zlib

ASSETS = Path(__file__).resolve().parents[1] / "Resources/Assets.xcassets"


def rounded_box(x, y, cx, cy, half_w, half_h, radius):
    dx, dy = abs(x - cx) - half_w + radius, abs(y - cy) - half_h + radius
    return math.hypot(max(0, dx), max(0, dy)) + min(max(dx, dy), 0) - radius


def tail(x, y, cx, cy, mirrored=False):
    # Signed distances to the three edges of a right isosceles triangle.
    dx = (cx - x) if mirrored else (x - cx)
    dy = y - cy
    return max(-dx, -dy, (dx + dy - 14) / math.sqrt(2))


def mix(a, b, amount):
    return tuple(round(first + (last - first) * amount) for first, last in zip(a, b))


def render(size):
    def coverage(distance):
        return min(1, max(0, .5 - distance * size / 100))

    rows = bytearray()
    for row in range(size):
        rows.append(0)
        y = (row + .5) * 100 / size
        for col in range(size):
            x = (col + .5) * 100 / size
            color = mix((52, 131, 250), (17, 57, 158), (x + 2 * y) / 300)
            back = min(rounded_box(x, y, 60, 38, 24, 16, 9), tail(x, y, 79, 50, mirrored=True))
            front = min(rounded_box(x, y, 42, 56, 26, 17, 10), tail(x, y, 21, 68))
            color = mix(color, (170, 216, 255), coverage(back))
            if front < 2.5:
                color = mix(color, (36, 100, 210), coverage(front - 2.0))
                color = mix(color, (249, 253, 255), coverage(front))
            strokes = min(rounded_box(x, y, 42, 53, 14, 1.9, 1.9),
                          rounded_box(x, y, 37, 61, 9, 1.9, 1.9))
            rows.extend(mix(color, (36, 100, 207), coverage(strokes)))
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    header = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


if __name__ == "__main__":
    (ASSETS / "AppIcon.appiconset/AppIcon.png").write_bytes(render(1024))
    mark = ASSETS / "BrandMark.imageset"
    mark.mkdir(exist_ok=True)
    (mark / "BrandMark.png").write_bytes(render(128))
    (mark / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "BrandMark.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1}
    }, indent=2) + "\n", encoding="utf8")
