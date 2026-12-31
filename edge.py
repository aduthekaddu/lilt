import sys, numpy as np
from PIL import Image
def comp(img, mask, bg):
    a = np.asarray(mask.convert("L"), float)[..., None] / 255
    return Image.fromarray((np.asarray(img.convert("RGB"), float) * a + np.array(bg) * (1 - a)).clip(0, 255).astype("uint8"))
def blur(a, r=3, n=2):
    for _ in range(n):
        for ax in (0, 1):
            p = np.cumsum(np.pad(a, [(r + 1, r) if i == ax else (0, 0) for i in range(a.ndim)], mode="edge"), axis=ax)
            k = 2 * r + 1
            a = (np.take(p, range(k, p.shape[ax]), axis=ax) - np.take(p, range(0, p.shape[ax] - k), axis=ax)) / k
    return a
def clean(img, mask):
    rgb = np.asarray(img.convert("RGB"), float); a = np.asarray(mask.convert("L"), float) / 255
    solid = (a > 0.96).astype(float)[..., None]
    num, den = blur(rgb * solid), blur(solid)
    fg = np.where(den > 1e-3, num / np.maximum(den, 1e-3), rgb)
    k = np.clip((0.98 - a) / 0.98, 0, 1)[..., None] ** 0.7
    return Image.fromarray((rgb * (1 - k) + fg * k).clip(0, 255).astype("uint8"))
name, x, y, w = sys.argv[1], *map(int, sys.argv[2:5])
img, mask = Image.open(f"{name}-in.png"), Image.open(f"{name}-mask.png")
mask = mask.resize(img.size, Image.LANCZOS)
tiles = []
for bg in [(255, 255, 255), (20, 20, 22), (90, 190, 120)]:
    for src in (img, clean(img, mask)):
        tiles.append(comp(src, mask, bg).crop((x, y, x + w, y + w)).resize((420, 420), Image.LANCZOS))
s = Image.new("RGB", (420 * 6, 420))
for i, t in enumerate(tiles): s.paste(t, (420 * i, 0))
s.save(f"/tmp/edge-{name}.png")
