#!/usr/bin/env python3
"""
img2header.py - pretvara sliku u image.h za TRMNL 7.5" DIY Kit (800x480).

Instalacija:  pip3 install pillow
Upotreba:
  python3 img2header.py slika.jpg                   # 2-bit: crna, 2 sive, bela (podrazumevano)
  python3 img2header.py slika.jpg --bits 1          # 1-bit: samo crno-belo
  python3 img2header.py slika.jpg --fit pad         # cela slika, beli okvir
  python3 img2header.py slika.jpg --white 235       # agresivnije belo (čistija pozadina)
  python3 img2header.py slika.jpg --dither fs       # Floyd-Steinberg (stari izgled)
  python3 img2header.py slika.jpg --dither none     # bez tačkica (grafika, tekst)
  python3 img2header.py slika.jpg -o ~/Documents/Arduino/trmnl_show_image/
  python3 img2header.py slika.jpg --bin -o .        # + image.bin za slanje preko Wi-Fi-ja

Uspravne slike se automatski rotiraju za 90°, pa kit treba okrenuti uspravno.
Izlaz:  image.h            (ide u folder skeča, pored .ino)
        image_preview.png  (da vidiš kako će izgledati pre upload-a)
"""
import argparse
from pathlib import Path

from PIL import Image, ImageFilter, ImageOps

W, H = 800, 480
LEVELS = (0, 85, 170, 255)          # crna, tamnosiva, svetlosiva, bela


def prep(img, fit):
    img = ImageOps.exif_transpose(img).convert("L")
    portrait = img.height > img.width
    tw, th = (H, W) if portrait else (W, H)
    if fit == "crop":
        img = ImageOps.fit(img, (tw, th), Image.LANCZOS)
    else:
        small = ImageOps.contain(img, (tw, th), Image.LANCZOS)
        canvas = Image.new("L", (tw, th), 255)
        canvas.paste(small, ((tw - small.width) // 2, (th - small.height) // 2))
        img = canvas
    if portrait:
        img = img.rotate(90, expand=True)
    return img


def prep_tones(g, white, black):
    """Autokontrast + skoro belo -> belo, skoro crno -> crno (isto kao eink2bit.py)."""
    g = ImageOps.autocontrast(g, cutoff=1)
    span = max(1, white - black)
    lut = [0 if p <= black else 255 if p >= white else int((p - black) * 255 / span)
           for p in range(256)]
    return g.point(lut)


def gray4_palette():
    pal = Image.new("P", (1, 1))
    flat = []
    for v in LEVELS:
        flat += [v, v, v]
    pal.putpalette(flat + [0] * (768 - len(flat)))
    return pal


def atkinson(g, levels):
    """Atkinson dithering: raspoređuje samo 3/4 greške, pa daje čistije površine
    i manje "peska" od Floyd-Steinberg-a. Vraća indekse 0..len(levels)-1."""
    w, h = g.size
    px = [float(p) for p in g.tobytes()]
    out = bytearray(w * h)
    n = len(levels)
    for y in range(h):
        row = y * w
        for x in range(w):
            i = row + x
            old = px[i]
            q = min(range(n), key=lambda k: abs(levels[k] - old))
            out[i] = q
            e = (old - levels[q]) / 8.0
            if x + 1 < w: px[i + 1] += e
            if x + 2 < w: px[i + 2] += e
            if y + 1 < h:
                j = i + w
                if x > 0: px[j - 1] += e
                px[j] += e
                if x + 1 < w: px[j + 1] += e
                if y + 2 < h: px[j + w] += e
    return Image.frombytes("L", (w, h), bytes(out))


def to_2bit(g, dither):
    """Vraća sliku sa indeksima 0..3 (0 = crno, 3 = belo)."""
    if dither == "atkinson":
        return atkinson(g, LEVELS)
    d = Image.FLOYDSTEINBERG if dither == "fs" else Image.NONE
    return Image.frombytes("L", g.size,
                           g.convert("RGB").quantize(palette=gray4_palette(), dither=d).tobytes())


def to_1bit(g, dither):
    if dither == "atkinson":
        idx = atkinson(g, (0, 255))
        return idx.point(lambda p: 255 if p else 0).convert("1", dither=Image.NONE)
    if dither == "fs":
        return g.convert("1", dither=Image.FLOYDSTEINBERG)
    return g.point(lambda p: 255 if p > 128 else 0).convert("1", dither=Image.NONE)


def c_array(name, data, comment):
    lines = ["  " + ", ".join(f"0x{b:02X}" for b in data[i:i + 20]) + ","
             for i in range(0, len(data), 20)]
    return (f"// {comment}\n"
            f"const uint8_t {name}[{len(data)}] PROGMEM = {{\n" + "\n".join(lines) + "\n};\n")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("-o", "--output", default=".", help="folder skeča (podrazumevano: trenutni)")
    ap.add_argument("--bits", type=int, choices=[1, 2], default=2)
    ap.add_argument("--fit", choices=["crop", "pad"], default="crop")
    ap.add_argument("--white", type=int, default=248)
    ap.add_argument("--black", type=int, default=12)
    ap.add_argument("--dither", choices=["atkinson", "fs", "none"], default="atkinson",
                    help="atkinson = najčistije (podrazumevano), fs = Floyd-Steinberg, none = bez tačkica")
    ap.add_argument("--no-sharpen", action="store_true", help="bez izoštravanja posle smanjivanja")
    ap.add_argument("--bin", action="store_true",
                    help="snimi i image.bin (sirovi podaci) za slanje preko Wi-Fi-ja")
    args = ap.parse_args()

    base = prep(Image.open(args.image), args.fit)
    if not args.no_sharpen:   # smanjivanje omekša detalje; vrati ih pre ditheringa
        base = base.filter(ImageFilter.UnsharpMask(radius=1.2, percent=120, threshold=2))
    g = prep_tones(base, args.white, args.black)
    out = Path(args.output).expanduser()
    out.mkdir(parents=True, exist_ok=True)

    if args.bits == 2:
        q = to_2bit(g, args.dither)
        idx = q.tobytes()                       # jedan bajt po pikselu, vrednost 0..3
        data = bytes((idx[i] << 4) | idx[i + 1] for i in range(0, len(idx), 2))
        assert len(data) == W * H // 2
        body = c_array("image_bits", data,
                       "4 bita po pikselu, 2 piksela u bajtu (levi u bitovima 7..4), "
                       "0=crno 1=tamnosivo 2=svetlosivo 3=belo")
        q.point(lambda p: LEVELS[p] if p < 4 else 255).save(out / "image_preview.png")
    else:
        bw = to_1bit(g, args.dither)
        data = bytes(b ^ 0xFF for b in bw.tobytes())   # 1 = crno za drawBitmap
        assert len(data) == W * H // 8
        body = c_array("image_bits", data, "1 bit po pikselu, MSB prvi, 1 = crno")
        bw.save(out / "image_preview.png")

    header = (f"// Generisano iz: {Path(args.image).name}\n#pragma once\n#include <pgmspace.h>\n\n"
              f"#define IMAGE_W {W}\n#define IMAGE_H {H}\n#define IMAGE_BITS {args.bits}\n\n" + body)
    (out / "image.h").write_text(header)
    if args.bin:
        (out / "image.bin").write_bytes(data)
        print(f"sirovo:  {out / 'image.bin'}")
    print(f"gotovo: {out / 'image.h'}  ({args.bits}-bit, {len(data)} bajtova)")
    print(f"pregled: {out / 'image_preview.png'}")


if __name__ == "__main__":
    main()
