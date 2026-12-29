"""Generate a private 100-point synthetic .iab test file (default 300 photos, or --photos 227) or check its exports.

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


def photo_counts(total_photos):
    if total_photos == 300:
        return [0 if i == 0 else 6 if i == 1 else 3 for i in range(100)]
    if total_photos < 0 or total_photos > 600:
        raise ValueError("total_photos must be between 0 and 600")
    counts = [0] * 100
    remaining = total_photos
    if remaining >= 6:
        counts[1] = 6
        remaining -= 6
    i = 2
    while remaining > 0:
        add = 2 if counts[i] == 0 and remaining >= 2 else 1
        if counts[i] + add > 6:
            add = 6 - counts[i]
        counts[i] += add
        remaining -= add
        i = 2 + (i - 1) % 98
    return counts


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


def generate(directory, total_photos=300):
    sample = Path(__file__).resolve().parents[1] / "apps/inspector/assets/training-sheet.pdf"
    with pymupdf.open(sample) as doc, pymupdf.open(stream=drawing(), filetype="pdf") as extra, pymupdf.open(sample) as other:
        doc.insert_pdf(extra)
        doc.insert_pdf(other, from_page=1, to_page=1)
        plan = doc.tobytes()
    counts = photo_counts(total_photos)
    photos, pins = [], []
    for i in range(100):
        sizes = []
        for _ in range(counts[i]):
            photo = frame(len(photos), i+1)
            photos.append(photo)
            sizes.append(len(photo))
        pins.append(dict(number=i+1, page=i//20+1, x=.1+.2*(i%5), y=.15+.22*((i%20)//5),
                         note=f"Sample observation {i+1:03d}" if i != 2 else "", photos=sizes))
    meta = json.dumps(dict(format="inspector-1", name="Capacity test.pdf", pdf=len(plan), pins=pins)).encode()
    data = struct.pack(">I", len(meta)) + meta + plan + b"".join(photos)
    directory.mkdir(parents=True, exist_ok=True)
    out = directory / "capacity.iab"
    if out.exists():
        out.unlink()
    with out.open("xb") as f:
        f.write(data)
        f.write(hashlib.sha256(data).digest())
    print(f"Generated {len(pins)} pins and {len(photos)} photos across five sheets.")


def signature(blob):
    with Image.open(io.BytesIO(blob)) as image:
        if image.size != (1200, 900):
            return None  # Overview or location crop.
        r, g, b = ImageStat.Stat(image.crop((540, 400, 630, 485))).median
        return round((r-50)/20) + 10*round((g-50)/20) + 100*round((b-60)/60)


def verify(directory, total_photos=300):
    counts = photo_counts(total_photos)
    labels = [f"Photo {i+1}{chr(65+j)}" for i in range(100) for j in range(counts[i])]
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
    assert frames == list(range(total_photos))
    with zipfile.ZipFile(directory / "bulk.docx") as archive:
        text = " ".join(ElementTree.fromstring(archive.read("word/document.xml")).itertext())
        assert all(note in text for note in notes)
        media = sorted((n for n in archive.namelist() if n.startswith("word/media/")),
                       key=lambda n: int(re.search(r"image(\d+)", n)[1]))
        assert [k for n in media if (k := signature(archive.read(n))) is not None] == frames
        assert re.findall(r"Photo \d+[A-Z]", text) == labels
    print(f"PASS notes, PDF links, page-level photo captions and Word media order ({total_photos} photos)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--photos", type=int, default=300)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        if not __debug__:
            parser.error("Verification needs Python assertions enabled")
        verify(args.directory, args.photos)
    else:
        generate(args.directory, args.photos)
