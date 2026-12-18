"""The DMG window's background (step RL1): flat #1C1D21, a thin white arrow at 35 % between the
two icon positions, and "Drag Penda to Applications" under it in Geist Medium 15 pt, #9EA3AD.
Writes a 1x and a 2x PNG; make-dmg.sh joins them into one HiDPI TIFF.

Usage: python3 dmg-background.py <out-1x.png> <out-2x.png>
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFont

WIDTH, HEIGHT = 660, 420
# Icon centres in the window (dmg-settings.py places the icons here).
APP_X, APPS_X, ICON_Y = 165, 495, 190
ICON = 128
GROUND = (0x1C, 0x1D, 0x21)
ARROW = (255, 255, 255, round(255 * 0.35))
TEXT = (0x9E, 0xA3, 0xAD)
LINE = "Drag Penda to Applications"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GEIST = os.path.join(ROOT, "app/Packages/PendaUI/Sources/PendaUI/Resources/Fonts/Geist-Medium.ttf")
SYSTEM = "/System/Library/Fonts/SFNS.ttf"


def font(size):
    for path in (GEIST, SYSTEM):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def draw(scale, out):
    image = Image.new("RGBA", (WIDTH * scale, HEIGHT * scale), GROUND + (255,))
    overlay = Image.new("RGBA", image.size, (0, 0, 0, 0))
    pen = ImageDraw.Draw(overlay)
    # The arrow: from just past the app icon's right edge to just before the Applications icon.
    gap = 28
    start = (APP_X + ICON / 2 + gap) * scale
    end = (APPS_X - ICON / 2 - gap) * scale
    y = ICON_Y * scale
    width = max(1, round(1.5 * scale))
    head = 9 * scale
    pen.line([(start, y), (end, y)], fill=ARROW, width=width)
    pen.line([(end - head, y - head), (end, y)], fill=ARROW, width=width, joint="curve")
    pen.line([(end - head, y + head), (end, y)], fill=ARROW, width=width, joint="curve")
    image = Image.alpha_composite(image, overlay)
    # The line, centred under the arrow, below the icons' labels.
    text = ImageDraw.Draw(image)
    type_ = font(15 * scale)
    box = text.textbbox((0, 0), LINE, font=type_)
    x = (WIDTH * scale - (box[2] - box[0])) / 2 - box[0]
    text.text((x, 300 * scale), LINE, font=type_, fill=TEXT)
    image.convert("RGB").save(out, dpi=(72 * scale, 72 * scale))


if __name__ == "__main__":
    draw(1, sys.argv[1])
    draw(2, sys.argv[2])
