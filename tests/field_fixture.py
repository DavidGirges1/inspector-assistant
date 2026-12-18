"""Create tiny, deterministic PDF and photo fixtures. No real inspection data."""
import argparse
from pathlib import Path
import struct
import zlib


def point_page(number, cx, cy):
    text = f"SYNTHETIC QA - sheet {number} - NOT FOR CONSTRUCTION"
    return (
        f"1 1 1 rg 0 0 480 320 re f\n"
        f"0.91 0.93 0.95 RG 0.5 w 40 40 400 240 re S\n"
        f"0.1 0.2 0.3 rg BT /F1 10 Tf 50 250 Td ({text}) Tj ET\n"
        f"1 0.75 0.1 rg {cx-7} {cy-7} 14 14 re f\n"
        f"0 0 0 RG 1 w {cx-10} {cy} m {cx+10} {cy} l S\n"
        f"{cx} {cy-10} m {cx} {cy+10} l S\n"
    ).encode()


def drawing():
    streams = [point_page(1, 120, 240), point_page(2, 140, 220)]
    pages = []
    for page, settings in enumerate(("", "/Rotate 90 /CropBox [40 40 440 280]")):
        pages.append(
            (f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 480 320] {settings} "
             f"/Resources << /Font << /F1 7 0 R >> >> /Contents {5+page} 0 R >>").encode()
        )
    objects = [b"<< /Type /Catalog /Pages 2 0 R >>",
               b"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>", *pages]
    for stream in streams:
        objects.append(f"<< /Length {len(stream)} >>\nstream\n".encode()+stream+b"endstream")
    objects.append(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(out))
        out.extend(f"{i} 0 obj\n".encode()+obj+b"\nendobj\n")
    xref = len(out)
    out.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode())
    for pos in offsets:
        out.extend(f"{pos:010} 00000 n \n".encode())
    out.extend((f"trailer\n<< /Size {len(objects)+1} /Root 1 0 R >>\n"
                f"startxref\n{xref}\n%%EOF\n").encode())
    return bytes(out)


def photo(colour):
    w, h = 64, 48
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag+data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\x00" + bytes(colour)*w)*h, 9)) + chunk(b"IEND", b""))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory", type=Path)
    args = p.parse_args()
    args.directory.mkdir(parents=True, exist_ok=True)
    files = {"training-sheet.pdf": drawing(), "orange.png": photo((248, 138, 52)),
             "blue.png": photo((40, 98, 208))}
    for name, data in files.items():
        # Avoid overwriting someone else's files or changing an existing fixture.
        dest = args.directory/name
        if dest.exists():
            if dest.read_bytes() != data:
                p.error(f"{dest} already exists with different contents")
        else:
            with dest.open("xb") as file:
                file.write(data)
    print("Sheet 1 cross: (0.25, 0.25). Sheet 2 rotated/cropped cross: (0.75, 0.25).")
