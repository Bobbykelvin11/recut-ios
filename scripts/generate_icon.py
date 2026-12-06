"""Draws the ReCut app icon (a film frame being re-cut, with a play triangle) -> AppIcon-1024.png."""
import os
from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(__file__), "..", "ReCut", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
S = 2048
top, bot = (255, 80, 110), (120, 40, 220)
grad = Image.linear_gradient("L").resize((S, S))
img = Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), grad).convert("RGBA")
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse([S * .1, -S * .1, S * .9, S * .55], fill=(255, 255, 255, 70))
img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(220)))

# two tilted film pieces = a cut
for angle, dx, dy, alpha in ((-8, -0.04, -0.03, 255), (8, 0.05, 0.05, 210)):
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    x0, y0, x1, y1 = S * .24, S * .26, S * .76, S * .74
    if alpha == 255:
        y1 = S * .49
    else:
        y0 = S * .51
    d.rounded_rectangle([x0, y0, x1, y1], int(S * .04), fill=(255, 255, 255, alpha))
    hole = S * .03
    y = y0 + S * .035
    while y + hole < y1 - S * .02:
        d.rounded_rectangle([x0 + S * .025, y, x0 + S * .025 + hole, y + hole], 8, fill=(60, 30, 120, 255))
        d.rounded_rectangle([x1 - S * .025 - hole, y, x1 - S * .025, y + hole], 8, fill=(60, 30, 120, 255))
        y += hole * 1.9
    layer = layer.rotate(angle, center=(S / 2, S / 2), resample=Image.BICUBIC)
    layer = layer.transform(layer.size, Image.AFFINE, (1, 0, -dx * S, 0, 1, -dy * S), resample=Image.BICUBIC)
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.paste((30, 10, 60, 120), mask=layer.split()[3])
    img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(40)))
    img = Image.alpha_composite(img, layer)

d = ImageDraw.Draw(img)
cx, cy, r = S * .5, S * .5, S * .11
d.polygon([(cx - r * .6, cy - r), (cx - r * .6, cy + r), (cx + r, cy)], fill=(255, 80, 110, 255))
img = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG")
print("wrote", OUT)
