#!/usr/bin/env python3
"""Sync the small VoxTranslate mark from the checked-in, opaque 1024px icon."""
from pathlib import Path
import argparse
import shutil
import struct
import subprocess
import tempfile

ASSETS = Path(__file__).resolve().parents[1] / "Resources/Assets.xcassets"
MASTER = ASSETS / "AppIcon.appiconset/AppIcon.png"
HEADER = ASSETS / "BrandMark.imageset/BrandMark.png"


def check_png(path, dimension):
    with path.open("rb") as source:
        raw = source.read(26)
    if (len(raw) != 26 or raw[:8] != b"\x89PNG\r\n\x1a\n" or raw[12:16] != b"IHDR"
            or struct.unpack(">IIBB", raw[16:]) != (dimension, dimension, 8, 2)):
        raise ValueError(f"Expected an opaque RGB {dimension} × {dimension} PNG at {path}")


def sync_mark():
    # Icon artwork is an asset, not a procedurally generated placeholder.
    # Never overwrite the master or replace the mark with an invalid file.
    with tempfile.TemporaryDirectory(dir=HEADER.parent) as temp:
        output = Path(temp) / HEADER.name
        if shutil.which("sips"):
            command = ["sips", "-z", "128", "128", str(MASTER), "--out", str(output)]
        elif shutil.which("magick"):
            command = ["magick", str(MASTER), "-resize", "128x128", "PNG24:" + str(output)]
        elif shutil.which("node"):
            command = ["node", "-e", "require('sharp')(process.argv[1]).resize(128,128)"
                       ".removeAlpha().png({compressionLevel:9}).toFile(process.argv[2])"
                       ".catch(e=>{console.error(e);process.exitCode=1})", str(MASTER), str(output)]
        else:
            raise SystemExit("To refresh the mark use sips, ImageMagick or Node with sharp.")
        subprocess.run(command, check=True)
        check_png(output, 128)
        output.replace(HEADER)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify bundled assets without writing them")
    args = parser.parse_args()
    check_png(MASTER, 1024)
    if not args.check:
        sync_mark()
    check_png(HEADER, 128)
    print("VoxTranslate app icon and header mark are valid RGB PNGs.")
