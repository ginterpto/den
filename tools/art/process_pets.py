#!/usr/bin/env python3
"""Raw Codex pet renders -> crisp, aligned, transparent pixel-art frames.

Usage: tools/art/process_pets.py [pet ...]
Reads art_source/pets/raw/<pet>/*.png, writes Sources/Den/Resources/Pets/<pet>/*.png (+ pet.json kept).
Steps: estimate the pixel-grid size, sample each grid cell at its centre (true pixels again),
key out the magenta background, crop every frame of a pet to their shared bounding box.
"""
import sys, os, json
from collections import Counter
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
RAW = os.path.join(ROOT, 'art_source/pets/raw')
OUT = os.path.join(ROOT, 'Sources/Den/Resources/Pets')

def is_bg(p):
    r, g, b = p[:3]
    # magenta and the pinkish-purple fringe the generator blends into it
    return r > 150 and b > 150 and g < 110 and abs(r - b) < 90

def grid_size(im):
    """Most common run length of identical colours along rows/cols ~ the pixel block size."""
    px = im.load(); w, h = im.size
    runs = Counter()
    for y in range(0, h, 7):
        run, prev = 1, px[0, y]
        for x in range(1, w):
            c = px[x, y]
            if max(abs(c[i] - prev[i]) for i in range(3)) < 24: run += 1
            else:
                if 4 <= run <= 40: runs[run] += 1
                run, prev = 1, c
    # blocks are not exactly integer: average the top few run lengths
    top = runs.most_common(6)
    return sum(k * v for k, v in top) / sum(v for _, v in top)

def pixelate(im, b):
    w, h = im.size
    nw, nh = round(w / b), round(h / b)
    src = im.load()
    out = Image.new('RGBA', (nw, nh))
    o = out.load()
    for y in range(nh):
        for x in range(nw):
            # majority colour of the cell's central 3x3 samples
            cx, cy = (x + 0.5) * w / nw, (y + 0.5) * h / nh
            samples = []
            for dy in (-0.2, 0, 0.2):
                for dx in (-0.2, 0, 0.2):
                    sx = min(w - 1, max(0, int(cx + dx * b))); sy = min(h - 1, max(0, int(cy + dy * b)))
                    samples.append(src[sx, sy][:3])
            bg = sum(1 for s in samples if is_bg(s))
            if bg >= 5: o[x, y] = (0, 0, 0, 0); continue
            fg = [s for s in samples if not is_bg(s)]
            # quantise a little so near-identical colours vote together
            q = Counter((r >> 3, g >> 3, bb >> 3) for r, g, bb in fg).most_common(1)[0][0]
            pick = [s for s in fg if (s[0] >> 3, s[1] >> 3, s[2] >> 3) == q][0]
            o[x, y] = (*pick, 255)
    # Purple fringe left where the outline was blended into the magenta key: drop it if it touches air.
    for _ in range(2):
        px = out.load()
        kill = []
        for y in range(nh):
            for x in range(nw):
                r, g, bb, a = px[x, y]
                if a and r > g + 35 and bb > g + 35 and abs(r - bb) < 110:
                    if any(not (0 <= x+dx < nw and 0 <= y+dy < nh) or px[x+dx, y+dy][3] == 0
                           for dx, dy in ((1,0),(-1,0),(0,1),(0,-1))):
                        kill.append((x, y))
        for k in kill: px[k] = (0, 0, 0, 0)
    return out

def process(pet):
    src_dir, dst_dir = os.path.join(RAW, pet), os.path.join(OUT, pet)
    os.makedirs(dst_dir, exist_ok=True)
    names = sorted(f for f in os.listdir(src_dir) if f.endswith('.png'))
    base = Image.open(os.path.join(src_dir, 'idle.png')).convert('RGB')
    b = grid_size(base)
    frames = {n: pixelate(Image.open(os.path.join(src_dir, n)).convert('RGB'), b) for n in names}
    boxes = [f.getbbox() for f in frames.values() if f.getbbox()]
    l = min(bx[0] for bx in boxes); t = min(bx[1] for bx in boxes)
    r = max(bx[2] for bx in boxes); btm = max(bx[3] for bx in boxes)
    side = max(r - l, btm - t) + 2
    for n, f in frames.items():
        canvas = Image.new('RGBA', (side, side), (0, 0, 0, 0))
        crop = f.crop((l, t, r, btm))
        # bottom-align so feet stay on the same line across frames
        canvas.paste(crop, ((side - (r - l)) // 2, side - (btm - t) - 1))
        canvas.save(os.path.join(dst_dir, n))
    print(f'{pet}: grid {b:.1f}px -> {side}x{side} sprite, {len(frames)} frames')

if __name__ == '__main__':
    for p in (sys.argv[1:] or sorted(os.listdir(RAW))):
        if os.path.isdir(os.path.join(RAW, p)): process(p)
