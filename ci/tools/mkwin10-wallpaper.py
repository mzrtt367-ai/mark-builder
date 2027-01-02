"""win10 wallpaper v2: low-poly daylight valley with a low sun, rays through the ridge notch,
four ridge layers with real value separation, and a small foreground tree as a focal point.

Same language and palette family as the other FOX walls. No animal, no moon.
"""
import math, random
from PIL import Image, ImageDraw, ImageFilter

W, H = 1920, 1080
rnd = random.Random(4242)

def lerp(a, b, t):
    t = max(0.0, min(1.0, t))
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def shade(c, k):
    return tuple(max(0, min(255, int(v * k))) for v in c)

img = Image.new("RGB", (W, H), (240, 232, 216))
d = ImageDraw.Draw(img)

# ---------------- sky: cool at the top, hot near the sun ----------------
SKY_TOP = (196, 214, 226)
SKY_MID = (245, 226, 190)
SKY_SUN = (255, 238, 198)
SUN_X, SUN_Y = int(W * 0.30), int(H * 0.575)
for y in range(0, int(H * 0.72)):
    t = y / (H * 0.72)
    base = lerp(SKY_TOP, SKY_MID, t ** 1.4)
    d.line([(0, y), (W, y)], fill=base)

# the sun's own glow, low and wide
glow = Image.new("RGB", (W, H), (0, 0, 0))
gd = ImageDraw.Draw(glow)
gd.ellipse([SUN_X - W * 0.30, SUN_Y - H * 0.26, SUN_X + W * 0.30, SUN_Y + H * 0.16],
           fill=(96, 76, 40))
gd.ellipse([SUN_X - W * 0.10, SUN_Y - H * 0.09, SUN_X + W * 0.10, SUN_Y + H * 0.05],
           fill=(120, 96, 54))
glow = glow.filter(ImageFilter.GaussianBlur(120))

# ---------------- ridge layers, back to front ----------------
# (base_y, amplitude, top colour, bottom colour, rows, seed, roughness)
LAYERS = [
    (H * 0.560, 26, (232, 206, 186), (214, 182, 160), 3, 7, 0.035),   # far, hazy
    (H * 0.640, 40, (214, 162, 118), (186, 132, 96), 3, 17, 0.05),    # mid-far
    (H * 0.740, 52, (172, 110, 74), (140, 84, 56), 3, 29, 0.06),      # mid
    (H * 0.855, 64, (104, 58, 40), (74, 40, 30), 2, 41, 0.07),        # near, deep shadow
]

def layer(top_y, amp, c_top, c_bot, rows, seed, rough, notch_x=None):
    r = random.Random(seed)
    cols = 34
    tops = []
    for c in range(cols + 1):
        x = c * W / cols
        y = top_y
        y += 0.55 * amp * math.sin(2 * math.pi * 1.0 * c / cols + seed)
        y += 0.30 * amp * math.sin(2 * math.pi * 3.0 * c / cols + seed * 0.7)
        y += r.uniform(-amp * 0.18, amp * 0.18)
        if notch_x is not None:
            # a notch the sun sits in: dip the ridge line near the sun
            dist = abs(x - notch_x) / (W * 0.10)
            if dist < 1.0:
                y += amp * 1.25 * (1 - dist) ** 2
        tops.append((x, y))
    grid = []
    for row in range(rows + 1):
        t = row / rows
        line = []
        for c in range(cols + 1):
            x = tops[c][0]
            y = tops[c][1] + (H - tops[c][1]) * (t ** 1.25)
            if row:
                x += r.uniform(-W / cols * 0.30, W / cols * 0.30)
                y += r.uniform(-H / rows * 0.10, H / rows * 0.10)
            line.append((x, y))
        grid.append(line)
    for row in range(rows):
        for c in range(cols):
            a, b = grid[row][c], grid[row][c + 1]
            e, f = grid[row + 1][c], grid[row + 1][c + 1]
            for tri in ((a, b, f), (a, f, e)):
                cy = sum(p[1] for p in tri) / 3
                base = lerp(c_top, c_bot, (cy - top_y) / max(1.0, H - top_y))
                ax, ay = tri[1][0] - tri[0][0], tri[1][1] - tri[0][1]
                bx, by = tri[2][0] - tri[0][0], tri[2][1] - tri[0][1]
                nz = ax * by - ay * bx
                k = 1.0 + (0.20 if nz < 0 else -0.20) + r.uniform(-rough, rough)
                # faces on the sun's side of the band catch more light than those away from it
                k *= 1.0 + 0.10 * (1.0 - min(1.0, abs((sum(p[0] for p in tri) / 3) - SUN_X) / (W * 0.6)))
                # crest light: faces near the top of the band catch the sun
                if cy - top_y < amp * 1.1:
                    k *= 1.06
                d.polygon(tri, fill=shade(base, k))

layer(*LAYERS[0])
layer(*LAYERS[1])
layer(LAYERS[2][0], LAYERS[2][1], LAYERS[2][2], LAYERS[2][3], LAYERS[2][4], LAYERS[2][5],
      LAYERS[2][6], notch_x=SUN_X)
layer(*LAYERS[3])

# ---------------- rays through the notch ----------------
rays = Image.new("RGB", (W, H), (0, 0, 0))
rd = ImageDraw.Draw(rays)
for i in range(13):
    ang = math.radians(-96 + i * 7.2 + rnd.uniform(-2, 2))
    length = H * (0.55 + rnd.uniform(-0.1, 0.18))
    x2 = SUN_X + math.cos(ang) * length
    y2 = SUN_Y + math.sin(ang) * length
    wid = W * (0.004 + rnd.uniform(0, 0.005))
    nx, ny = -math.sin(ang) * wid, math.cos(ang) * wid
    rd.polygon([(SUN_X, SUN_Y), (x2 + nx, y2 + ny), (x2 - nx, y2 - ny)],
               fill=(int(16 + rnd.uniform(0, 9)), int(13 + rnd.uniform(0, 7)), int(7 + rnd.uniform(0, 4))))
rays = rays.filter(ImageFilter.GaussianBlur(13))
# only above the sun, and only over the sky and far ridges
mask = Image.new("L", (W, H), 0)
md = ImageDraw.Draw(mask)
md.rectangle([0, 0, W, int(H * 0.66)], fill=255)
mask = mask.filter(ImageFilter.GaussianBlur(40))
img = Image.composite(Image.blend(img, Image.new("RGB", (W, H), (0, 0, 0)), 0.0), img, 0)
px, rp, mp = img.load(), rays.load(), mask.load()
for y in range(H):
    for x in range(W):
        pr, pg, pb = px[x, y]
        rr, rg, rb = rp[x, y]
        m = mp[x, y] / 255.0
        px[x, y] = (min(255, int(pr + rr * m)), min(255, int(pg + rg * m)), min(255, int(pb + rb * m)))

# sun disc, small and hot, sitting in the notch
d = ImageDraw.Draw(img)
d.ellipse([SUN_X - 26, SUN_Y - 26, SUN_X + 26, SUN_Y + 26], fill=(255, 250, 232))
sun_glow = Image.new("RGB", (W, H), (0, 0, 0))
sd = ImageDraw.Draw(sun_glow)
sd.ellipse([SUN_X - 90, SUN_Y - 90, SUN_X + 90, SUN_Y + 90], fill=(90, 76, 46))
sun_glow = sun_glow.filter(ImageFilter.GaussianBlur(46))

# ---------------- foreground: one low-poly tree, lower right ----------------
TX, TY = int(W * 0.80), int(H * 0.90)
tree = [(TX, TY - 300), (TX - 52, TY - 190), (TX - 30, TY - 190), (TX - 78, TY - 96),
        (TX - 34, TY - 96), (TX - 96, TY), (TX + 96, TY), (TX + 34, TY - 96),
        (TX + 78, TY - 96), (TX + 30, TY - 190), (TX + 52, TY - 190)]
for i in range(len(tree)):
    a = tree[i]
    b = tree[(i + 1) % len(tree)]
    k = 0.78 + 0.30 * (1 - (a[1] - (TY - 300)) / 300.0)
    if a[0] < TX:
        k *= 1.30          # the sun is on the left, so the left faces are lit
    else:
        k *= 0.86
    d.polygon([a, b, (TX, TY)], fill=shade((176, 116, 70), k))
d.polygon([(TX - 6, TY), (TX + 6, TY), (TX + 5, TY - 34), (TX - 5, TY - 34)], fill=(120, 74, 46))
for i in range(len(tree)):
    a = tree[i]
    b = tree[(i + 1) % len(tree)]
    if a[0] <= TX and b[0] <= TX:
        d.line([a, b], fill=(236, 190, 132), width=3)

img = img.filter(ImageFilter.GaussianBlur(0.3))
px, gp = img.load(), glow.load()
for y in range(H):
    for x in range(W):
        pr, pg, pb = px[x, y]
        gr, gg, gb = gp[x, y]
        px[x, y] = (min(255, pr + gr), min(255, pg + gg), min(255, pb + gb))
px, sp = img.load(), sun_glow.load()
for y in range(H):
    for x in range(W):
        pr, pg, pb = px[x, y]
        sr, sg, sb = sp[x, y]
        px[x, y] = (min(255, pr + sr), min(255, pg + sg), min(255, pb + sb))

img.save("/tmp/win10_v2.jpg", quality=92, subsampling=0)
print("written", img.size)
