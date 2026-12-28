"""Generate a private 100-point, 300-photo .iab test file or check its exports.

Run from the root with Python 3, PyMuPDF and Pillow installed. Supply a
private directory. Restore capacity.iab in the offline app and save both A4
reports there as bulk.pdf and bulk.docx. Run again with --check.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import struct
from xml.etree import ElementTree
import zipfile

from PIL import Image, ImageDraw, ImageStat
import pymupdf
from field_fixture import drawing


def photo_count(i):
    return 0 if i == 0 else 6 if i == 1 else 3


def frame(k, pin):
    colour = (50 + k % 10 * 20, 50 + k // 10 % 10 * 20, 60 + k // 100 * 60)
    with Image.new("RGB", (1600, 1200), colour) as image:
        pen = ImageDraw.Draw(image)
        for x in range(0, 1600, 185):
            pen.line((x, 0, x + 240, 1200), fill="white", width=3)
        pen.text((40, 60), f"Test frame {k+1}    /    pin {pin}", fill="black", font_size=44)
        data = io.BytesIO()
        image.save(data, format="JPEG", quality=89)
        return data.getvalue()


def generate(directory):
    sample = Path(__file__).resolve().parents[1] / "apps/inspector/assets/training-sheet.pdf"
    with pymupdf.open(sample) as doc, pymupdf.open(stream=drawing(), filetype="pdf") as extra, pymupdf.open(sample) as other:
        doc.insert_pdf(extra)
        doc.insert_pdf(other, from_page=1, to_page=1)
        plan = doc.tobytes()
    photos, pins = [], []
    for i in range(100):
        sizes = []
        for _ in range(photo_count(i)):
            photo = frame(len(photos), i+1)
            photos.append(photo)
            sizes.append(len(photo))
        pins.append(dict(number=i+1, page=i//20+1, x=.1+.2*(i%5), y=.15+.22*((i%20)//5),
                         note=f"Sample observation {i+1:03d}" if i != 2 else "", photos=sizes))
    meta = json.dumps(dict(format="inspector-1", name="Capacity test.pdf", pdf=len(plan), pins=pins)).encode()
    data = struct.pack(">I", len(meta)) + meta + plan + b"".join(photos)
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / "capacity.iab").open("xb") as f:
        f.write(data)
        f.write(hashlib.sha256(data).digest())
    print(f"Generated {len(pins)} pins and {len(photos)} photos across five sheets.")


def signature(blob):
    with Image.open(io.BytesIO(blob)) as image:
        if image.size != (1200, 900):
            return None  # Overview or location crop.
        r, g, b = ImageStat.Stat(image.crop((540, 400, 630, 485))).median
        return round((r-50)/20) + 10*round((g-50)/20) + 100*round((b-60)/60)


def verify(directory):
    labels = [f"Photo {i+1}{chr(65+j)}" for i in range(100) for j in range(photo_count(i))]
    notes = [f"Sample observation {i+1:03d}" for i in range(100) if i != 2]
    frames = []
    with pymupdf.open(directory / "bulk.pdf") as doc:
        text = " ".join(page.get_text() for page in doc)
        assert all(note in text for note in notes)
        assert sum(len(page.get_links()) for page in doc) >= 200
        for page in doc:
            ids = [signature(doc.extract_image(x[0])["image"]) for x in page.get_images()]
            ids = [k for k in ids if k is not None]
            assert re.findall(r"Photo \d+[A-Z]", page.get_text()) == [labels[k] for k in ids], page.number
            frames.extend(ids)
    assert frames == list(range(300))
    with zipfile.ZipFile(directory / "bulk.docx") as archive:
        text = " ".join(ElementTree.fromstring(archive.read("word/document.xml")).itertext())
        assert all(note in text for note in notes)
        media = sorted((n for n in archive.namelist() if n.startswith("word/media/")),
                       key=lambda n: int(re.search(r"image(\d+)", n)[1]))
        assert [k for n in media if (k := signature(archive.read(n))) is not None] == frames
        assert re.findall(r"Photo \d+[A-Z]", text) == labels
    print("PASS notes, PDF links, page-level photo captions and Word media order")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        if not __debug__:
            parser.error("Verification needs Python assertions enabled")
        verify(args.directory)
    else:
        generate(args.directory)
