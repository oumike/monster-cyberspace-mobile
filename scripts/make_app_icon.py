#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Draws the 1024x1024 app icon from the monster in the CardputerZero
# launcher's icon (monster-cyberspace/linux/packaging/make_icon.py): 20x20
# pixel art at 48x on black with a 32 px border. App icons may not have an
# alpha channel, so this writes plain RGB. Standard library only.
import os
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, "monster-cyberspace", "linux", "packaging"))
from make_icon import ART, COLOURS, chunk  # noqa: E402

SCALE = 48
BORDER = 32
BLACK = (0, 0, 0)


def colour(ch):
    r, g, b, a = COLOURS[ch]
    return (r, g, b) if a else BLACK


def main():
    side = len(ART[0]) * SCALE + 2 * BORDER
    clear = bytes(BLACK) * side
    rows = [clear] * BORDER
    for line in ART:
        px = [BLACK] * BORDER + [colour(ch) for ch in line for _ in range(SCALE)] + [BLACK] * BORDER
        rows += [bytes(c for p in px for c in p)] * SCALE
    rows += [clear] * BORDER
    raw = b"".join(b"\0" + r for r in rows)
    data = (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9))
            + chunk(b"IEND", b""))
    out = os.path.join(ROOT, "apple", "Resources", "Assets.xcassets", "AppIcon.appiconset", "icon-1024.png")
    with open(out, "wb") as fh:
        fh.write(data)
    print(out)


if __name__ == "__main__":
    main()
