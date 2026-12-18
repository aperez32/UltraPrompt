"""Render a `tmux capture-pane -e` dump (truecolor SGR) to a PNG, so a
terminal frame can be looked at as an image. Dev tool.
  python ansi2png.py in.ansi out.png [crop_col]"""
import re, sys
from PIL import Image, ImageDraw, ImageFont

# The terminal's default background. Neovim leaves cells at the default when
# it believes that equals its Normal background (#14161b in the default
# colorscheme), so render default the same way.
DEFAULT_BG = (20, 22, 27)
src, dst = sys.argv[1], sys.argv[2]
crop = int(sys.argv[3]) if len(sys.argv) > 3 else 0
font = ImageFont.truetype('/System/Library/Fonts/Menlo.ttc', 15)
cw, ch = 9, 18
rows = open(src, encoding='utf-8', errors='replace').read().split('\n')
cells = []
for line in rows:
    fg, bg, bold, out = (220, 220, 220), DEFAULT_BG, False, []
    for tok in re.split(r'(\x1b\[[0-9;]*m)', line):
        m = re.match(r'\x1b\[([0-9;]*)m', tok)
        if m:
            p = [int(x) if x else 0 for x in m.group(1).split(';')] or [0]
            i = 0
            while i < len(p):
                if p[i] == 0: fg, bg, bold = (220, 220, 220), DEFAULT_BG, False
                elif p[i] == 1: bold = True
                elif p[i] == 38 and p[i+1] == 2: fg = tuple(p[i+2:i+5]); i += 4
                elif p[i] == 48 and p[i+1] == 2: bg = tuple(p[i+2:i+5]); i += 4
                elif p[i] == 39: fg = (220, 220, 220)
                elif p[i] == 49: bg = DEFAULT_BG
                i += 1
        else:
            for c in tok: out.append((c, fg, bg))
    cells.append(out[crop:])
w = max(len(r) for r in cells)
img = Image.new('RGB', (w * cw, len(cells) * ch), DEFAULT_BG)
d = ImageDraw.Draw(img)
for y, r in enumerate(cells):
    for x, (c, fg, bg) in enumerate(r):
        d.rectangle([x * cw, y * ch, (x + 1) * cw, (y + 1) * ch], fill=bg)
        if c != ' ': d.text((x * cw, y * ch), c, font=font, fill=fg)
img.save(dst)
