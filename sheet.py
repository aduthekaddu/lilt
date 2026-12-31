import sys
from PIL import Image, ImageDraw
out, cols, cell = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]); files = sys.argv[4:]
rows = (len(files) + cols - 1) // cols
s = Image.new("RGB", (cols * cell, rows * (cell + 16)), (40, 40, 40)); d = ImageDraw.Draw(s)
for i, f in enumerate(files):
    im = Image.open(f).convert("RGBA"); im.thumbnail((cell - 6, cell - 6), Image.LANCZOS)
    x, y = (i % cols) * cell, (i // cols) * (cell + 16)
    s.paste(im, (x + 3, y + 3), im); d.text((x + 4, y + cell), f.split("/")[-1][:40], fill=(230, 230, 230))
s.save(out)
