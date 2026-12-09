#!/usr/bin/env python3
"""Draw the .dmg window background. Run by hand, then commit the output.

Output: app/packaging/dmg-background.tiff (1x and 2x in one file).
Needs Pillow and the macOS tool tiffutil.
"""
import math
import os
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

W, H = 660, 400            # window size in points
SS = 4                     # supersampling factor
INK = (34, 40, 58)
PAPER = (253, 246, 237)
ORANGE = (240, 90, 40)
PEACH = (255, 160, 100)
SOFT = (255, 226, 200)
FONT = "/System/Library/Fonts/Supplemental/Arial Rounded Bold.ttf"


def draw(scale):
    k = scale * SS
    img = Image.new("RGB", (W * k, H * k), PAPER)
    d = ImageDraw.Draw(img)

    def box(x, y, s, color, r=None):
        r = s * 0.28 if r is None else r
        d.rounded_rectangle([x * k, y * k, (x + s) * k, (y + s) * k], r * k, fill=color)

    # Heatmap cells as confetti in the corners.
    cells = [
        (28, 30, 20, SOFT), (54, 30, 20, PEACH), (28, 56, 20, PEACH), (54, 56, 20, SOFT),
        (586, 30, 20, PEACH), (612, 30, 20, SOFT), (586, 56, 20, SOFT), (612, 56, 20, ORANGE),
        (28, 330, 20, SOFT), (54, 330, 20, SOFT), (586, 330, 20, SOFT), (612, 330, 20, PEACH),
    ]
    for x, y, s, c in cells:
        box(x, y, s, c)

    # Title.
    title = ImageFont.truetype(FONT, 26 * k)
    sub = ImageFont.truetype(FONT, 13 * k)
    d.text((W / 2 * k, 52 * k), "Pop me in Applications!", font=title, fill=INK, anchor="mm")
    d.text((W / 2 * k, 82 * k), "then your screen time becomes a cute heatmap", font=sub,
           fill=(150, 130, 115), anchor="mm")

    # Dashed arc arrow between the two icons (icons sit at y=190).
    cx, cy, r = W / 2, 215, 95
    A0, A1 = math.radians(-150), math.radians(-30)
    n = 40
    pts = [(cx + r * math.cos(A0 + (A1 - A0) * i / n), cy + r * math.sin(A0 + (A1 - A0) * i / n))
           for i in range(n + 1)]
    for x, y in pts[1:-2:3]:
        d.ellipse([(x - 2.5) * k, (y - 2.5) * k, (x + 2.5) * k, (y + 2.5) * k], fill=ORANGE)
    # Arrow head along the tangent at the end of the arc.
    ex, ey = pts[-1]
    tx, ty = -math.sin(A1), math.cos(A1)
    nx, ny = -ty, tx
    head = [(ex + tx * 22, ey + ty * 22), (ex + nx * 8, ey + ny * 8), (ex - nx * 8, ey - ny * 8)]
    d.polygon([(x * k, y * k) for x, y in head], fill=ORANGE)

    # A little cell character under the arc.
    fx, fy, fs = cx - 19, 140, 38
    box(fx, fy, fs, ORANGE, r=11)
    for ex in (fx + 11, fx + 27):
        d.ellipse([(ex - 2.5) * k, (fy + 15 - 2.5) * k, (ex + 2.5) * k, (fy + 15 + 2.5) * k], fill=PAPER)
    d.arc([(fx + 12) * k, (fy + 17) * k, (fx + 26) * k, (fy + 30) * k], 20, 160, fill=PAPER, width=int(2.5 * k))
    for bx in (fx + 5, fx + 28):
        d.ellipse([bx * k, (fy + 21) * k, (bx + 6) * k, (fy + 26) * k], fill=PEACH)

    # Sparkles.
    for sx, sy, sr in [(120, 120, 7), (545, 135, 6), (92, 292, 5), (570, 285, 7), (330, 305, 5)]:
        pts4 = []
        for j in range(8):
            a = math.radians(j * 45 - 90)
            r = sr if j % 2 == 0 else sr * 0.3
            pts4.append(((sx + r * math.cos(a)) * k, (sy + r * math.sin(a)) * k))
        d.polygon(pts4, fill=PEACH)

    # Footer hint. Keep it above y=360 so the title bar does not hide it.
    foot = ImageFont.truetype(FONT, 12 * k)
    d.text((W / 2 * k, 345 * k), "First time? Right-click the app, then choose Open.",
           font=foot, fill=(170, 150, 135), anchor="mm")

    return img.resize((W * scale, H * scale), Image.LANCZOS)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, "dmg-background.tiff")
    with tempfile.TemporaryDirectory() as tmp:
        p1, p2 = os.path.join(tmp, "bg.png"), os.path.join(tmp, "bg@2x.png")
        draw(1).save(p1, dpi=(72, 72))
        draw(2).save(p2, dpi=(144, 144))
        subprocess.run(["tiffutil", "-cathidpicheck", p1, p2, "-out", out], check=True)
    print("wrote", out)


if __name__ == "__main__":
    main()
