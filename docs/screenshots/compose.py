"""Composes the screenshots in this folder, side by side on one background, into ../screenshot.png.

    uv run --with pillow docs/screenshots/compose.py

The screenshots are used at their own pixel size: taken on 2x displays, their text is the same height.
They are lined up by the top of the "Headroom" title in each panel, measured in pixels from the top of
the image; add a row to SCREENSHOTS for a new platform.
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).resolve().parent
OUTPUT = HERE.parent / "screenshot.png"

# (file, top of the panel title in pixels), left to right.
SCREENSHOTS = [
    ("macos.png", 113),
    ("windows.png", 61),
    ("gnome.png", 132),
]

PADDING = 80
GAP = 64
RADIUS = 24
SHADOW_BLUR = 28
SHADOW_OFFSET = 12
TOP_COLOR = (238, 242, 248)
BOTTOM_COLOR = (214, 223, 236)


def rounded(image: Image.Image) -> Image.Image:
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, image.width - 1, image.height - 1), RADIUS, fill=255)
    result = image.convert("RGBA")
    result.putalpha(mask)
    return result


def main() -> None:
    shots = [(rounded(Image.open(HERE / name)), title) for name, title in SCREENSHOTS]
    anchor = max(title for _, title in shots)
    tops = [anchor - title for _, title in shots]
    width = PADDING * 2 + sum(image.width for image, _ in shots) + GAP * (len(shots) - 1)
    height = PADDING * 2 + max(top + image.height for (image, _), top in zip(shots, tops))

    canvas = Image.new("RGBA", (width, height))
    draw = ImageDraw.Draw(canvas)
    for y in range(height):
        t = y / max(height - 1, 1)
        draw.line([(0, y), (width, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(TOP_COLOR, BOTTOM_COLOR)))

    shadow = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    x = PADDING
    places = []
    for (image, _), top in zip(shots, tops):
        y = PADDING + top
        places.append((image, x, y))
        silhouette = Image.new("RGBA", image.size, (20, 30, 50, 90))
        shadow.paste(silhouette, (x, y + SHADOW_OFFSET), image)
        x += image.width + GAP
    canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(SHADOW_BLUR)))
    for image, x, y in places:
        canvas.alpha_composite(image, (x, y))

    canvas.convert("RGB").save(OUTPUT, optimize=True)
    print(f"Wrote {OUTPUT} ({width}x{height})")


if __name__ == "__main__":
    main()
