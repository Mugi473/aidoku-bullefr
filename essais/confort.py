"""Deux chapitres dessinés, avec une double page dans le premier, pour les essais de lecture."""
import io, os, sys, zipfile
from PIL import Image, ImageDraw, ImageFont

font = ImageFont.load_default(size=150)
os.makedirs(sys.argv[1], exist_ok=True)
for chapter, sizes in ((1, [(1000, 1450), (2000, 1450), (1000, 1450)]), (2, [(1000, 1450)] * 3)):
    with zipfile.ZipFile(os.path.join(sys.argv[1], f"Confort {chapter:03}.cbz"), "w") as z:
        for i, size in enumerate(sizes, 1):
            image = Image.new("RGB", size, ("#d9534f", "#5bc0de", "#5cb85c")[i - 1])
            d = ImageDraw.Draw(image)
            d.rectangle((30, 30, size[0] - 30, size[1] - 30), outline="black", width=12)
            d.text((size[0] / 2, size[1] / 2), f"C{chapter} P{i}", fill="black", font=font, anchor="mm")
            b = io.BytesIO(); image.save(b, "PNG"); z.writestr(f"{i:03}.png", b.getvalue())
