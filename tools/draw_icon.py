"""Draws the app icon: the logo's two hinged limbs on a frame of film, with the crossbar in grease-pencil yellow."""
import math
from PIL import Image, ImageDraw
S = 4096
def icon(ground, limb, bar, name):
    im = Image.new("RGB", (S, S), ground); d = ImageDraw.Draw(im); k = S / 100 * 0.82; ox = oy = S * 0.09
    P = lambda x, y: (ox + x * k, oy + y * k)
    top = (50, 17); L = 70; a = 0.44; feet = [(top[0] + s * math.sin(a) * L, top[1] + math.cos(a) * L) for s in (-1, 1)]
    along = lambda p, f: (top[0] + (p[0] - top[0]) * f, top[1] + (p[1] - top[1]) * f)
    def line(p, q, w, c):
        p, q, r = P(*p), P(*q), w * k / 2; d.line([p, q], fill=c, width=int(r * 2))
        for x, y in (p, q): d.ellipse([x - r, y - r, x + r, y + r], fill=c)
    for f in feet: line(along(f, 0.17), along(f, 0.83), 11.5, limb)
    line(along(feet[0], 0.6), along(feet[1], 0.6), 8, bar)
    def ring(p, r, w):
        x, y = P(*p); r, w = r * k, w * k
        d.ellipse([x - r - w / 2, y - r - w / 2, x + r + w / 2, y + r + w / 2], fill=limb); d.ellipse([x - r + w / 2, y - r + w / 2, x + r - w / 2, y + r - w / 2], fill=ground)
    ring(top, 7.6, 5); [ring(f, 6.2, 5) for f in feet]
    im.resize((1024, 1024), Image.LANCZOS).save(f"Armature/Assets.xcassets/AppIcon.appiconset/{name}.png", optimize=True)
icon((244, 198, 58), (23, 22, 20), (255, 255, 255), "icon")
icon((24, 25, 27), (240, 241, 241), (244, 198, 58), "icon-dark")
icon((0, 0, 0), (225, 225, 225), (150, 150, 150), "icon-tinted")
