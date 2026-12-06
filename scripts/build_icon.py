#!/usr/bin/env python3
"""
Build the app icon set.

    python3 scripts/build_icon.py                 # placeholder: paper + ink stroke
    python3 scripts/build_icon.py artwork.png     # real artwork, centre-cropped square

Writes Journal/Shared/Assets.xcassets/AppIcon.appiconset: one 1024 iOS icon
and the full macOS size ladder. Icons are flattened to RGB because App Store
Connect rejects an icon with an alpha channel.

The placeholder is deliberately modest (warm paper, one brush-like ink line,
in the spirit of Transcribe and Minerva's painterly icons) and is meant to be
replaced by real artwork.
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Journal/Shared/Assets.xcassets/AppIcon.appiconset"
SIZE = 1024


def placeholder() -> Image.Image:
    rng = np.random.default_rng(7)
    paper = np.empty((SIZE, SIZE, 3), dtype=np.float32)
    paper[:] = (244, 236, 220)
    paper += rng.normal(0, 4.0, (SIZE, SIZE, 1))                     # grain
    blotch = Image.fromarray(rng.normal(0, 1, (32, 32)).astype(np.float32), mode="F")
    blotch = np.asarray(blotch.resize((SIZE, SIZE), Image.BICUBIC)) * 5
    paper += blotch[..., None]                                       # uneven wash
    img = Image.fromarray(np.clip(paper, 0, 255).astype(np.uint8), "RGB")

    # One ink stroke: a gentle rising line with a tapered, slightly wavering edge.
    ink = Image.new("L", (SIZE, SIZE), 0)
    d = ImageDraw.Draw(ink)
    xs = np.linspace(250, 780, 400)
    for i, x in enumerate(xs):
        t = i / (len(xs) - 1)
        y = 640 - 210 * t + 22 * np.sin(t * 5.2) + rng.normal(0, 1.2)
        w = 10 + 34 * np.sin(np.pi * t) ** 0.8 + rng.normal(0, 1.5)
        d.ellipse((x - w, y - w * 0.6, x + w, y + w * 0.6), fill=235)
    # A small dot, like the full stop after a sentence.
    d.ellipse((800, 405, 842, 447), fill=235)
    ink = ink.filter(ImageFilter.GaussianBlur(2.2))
    color = Image.new("RGB", (SIZE, SIZE), (38, 52, 74))             # blue-black ink
    img.paste(color, (0, 0), ink)
    return img


def from_artwork(path: str) -> Image.Image:
    src = Image.open(path).convert("RGB")
    side = min(src.size)
    left, top = (src.width - side) // 2, (src.height - side) // 2
    return src.crop((left, top, left + side, top + side)).resize((SIZE, SIZE), Image.LANCZOS)


def main() -> None:
    master = from_artwork(sys.argv[1]) if len(sys.argv) > 1 else placeholder()
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.png"):
        old.unlink()

    images = [{"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
    master.save(OUT / "icon-1024.png")
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = points * scale
            name = f"mac-{points}@{scale}x.png"
            master.resize((px, px), Image.LANCZOS).save(OUT / name)
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})

    (OUT / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    (OUT.parent / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    print(f"Wrote {len(images)} icons to {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
