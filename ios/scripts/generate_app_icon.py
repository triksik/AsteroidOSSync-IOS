#!/usr/bin/env python3
"""Regenerate AppIcon-1024.png using only the Python standard library.

The committed PNG is the source of truth; this exists so the icon can be
recreated in environments that cannot carry binary files (for example a
text-only patch or PR), where Contents.json would otherwise reference a
missing file. CI runs it only when the PNG is absent.

Usage: python3 ios/scripts/generate_app_icon.py [output-path]
"""

import math
import struct
import sys
import zlib
from pathlib import Path

SIZE = 1024
CENTER = 512

BACKGROUND = (16, 24, 40)
FACE = (24, 34, 52)
STRAP = (38, 64, 96)
ACCENT = (120, 200, 255)
STEEL = (70, 110, 150)
HAND = (240, 248, 255)


def in_rounded_rect(x, y, x0, y0, x1, y1, radius):
    cx = min(max(x, x0 + radius), x1 - radius)
    cy = min(max(y, y0 + radius), y1 - radius)
    return (x - cx) ** 2 + (y - cy) ** 2 <= radius**2


def in_circle(x, y, radius):
    return (x - CENTER) ** 2 + (y - CENTER) ** 2 <= radius**2


def in_hour_hand(x, y):
    # Flat-capped bar, 34px wide, pointing at 4 o'clock (28 degrees
    # below horizontal), 145px long from the centre.
    dx, dy = x - CENTER, y - CENTER
    along = dx * math.cos(math.radians(28)) + dy * math.sin(math.radians(28))
    across = -dx * math.sin(math.radians(28)) + dy * math.cos(math.radians(28))
    return 0 <= along <= 145 and abs(across) <= 17


def pixel(x, y):
    color = BACKGROUND
    if in_rounded_rect(x, y, 412, 60, 612, 964, 62):
        color = STRAP
    if in_circle(x, y, 300):
        color = ACCENT
    if in_circle(x, y, 272):
        color = FACE
    if in_circle(x, y, 240):
        color = STEEL
    if in_circle(x, y, 230):
        color = FACE
    if in_hour_hand(x, y):
        color = ACCENT
    if 495 <= x <= 528 and 340 <= y <= CENTER:  # minute hand, pointing at 12
        color = HAND
    if in_circle(x, y, 30):  # hub
        color = HAND
    return color


def write_png(path):
    raw = bytearray()
    for y in range(SIZE):
        raw.append(0)  # filter: none
        for x in range(SIZE):
            raw.extend(pixel(x, y))

    def chunk(kind, data):
        return (
            struct.pack(">I", len(data))
            + kind
            + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
        )

    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )
    Path(path).write_bytes(png)


if __name__ == "__main__":
    default = (
        Path(__file__).resolve().parent.parent
        / "App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
    )
    write_png(sys.argv[1] if len(sys.argv) > 1 else default)
