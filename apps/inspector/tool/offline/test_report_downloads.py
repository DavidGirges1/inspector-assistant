"""Real offline UI -> PDF, DOCX, PDF, DOCX. Requires Python Playwright, Pillow, PyMuPDF.
Usage: CHROMIUM_PATH=/path/to/chromium python3 tool/offline/test_report_downloads.py build/web
The synthetic inspection lives in a disposable browser context. No accounts or live endpoints.
"""
import argparse
from contextlib import ExitStack
from functools import partial
import http.server
import io
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import threading
import time
import zipfile
from xml.etree import ElementTree as ET

import fitz
from PIL import Image, ImageDraw, ImageOps, ImageStat
from playwright.sync_api import sync_playwright


def sample(directory):
    patterns = [
        [(220, 30, 35), (35, 190, 100), (35, 65, 200), (240, 180, 50)],
        [(45, 90, 180), (200, 40, 130), (25, 170, 185), (200, 210, 70)],
        [(165, 70, 25), (26, 75, 90), (230, 125, 180), (60, 170, 75)],
    ]
    files = []
    for i, (size, colors) in enumerate(zip([(2100, 1500), (2048, 1536), (900, 600)], patterns)):
        w, h = size
        im = Image.new("RGB", size)
        draw = ImageDraw.Draw(im)
        for q, color in enumerate(colors):
            x = (q % 2) * (w // 2)
            y = (q // 2) * (h // 2)
            draw.rectangle((x, y, x+w//2, y+h//2), fill=color)
        for x in range(0, w, 145):
            draw.line((x, 0, x + 100, h), fill="gray", width=2)
        name = directory / (f"camera-{i}.jpg" if i < 2 else "detail.png")
        if i < 2:
            exif = Image.Exif()
            exif[274] = (6, 1)[i]
            exif[270] = "PRIVATE-INSPECTOR-QA"
            exif[34853] = {1: "N", 2: (1.0, 2.0, 3.0), 3: "E", 4: (4.0, 5.0, 6.0)}
            im.save(name, quality=90, exif=exif)
            with Image.open(name) as check:
                assert check.getexif().get_ifd(34853)
        else:
            im.save(name)
        files.append(name)
    return files


def signature(im):
    rgb = im.convert("RGB")
    return [v for y in (.25, .75) for x in (.25, .75)
            for v in ImageStat.Stat(rgb.crop((int(rgb.width*x)-5, int(rgb.height*y)-5,
                                              int(rgb.width*x)+6, int(rgb.height*y)+6))).median]


def inspect(path, files, notes):
    labels = ["Photo 1A", "Photo 1B", "Photo 2A"]
    if path.suffix == ".docx":
        with zipfile.ZipFile(path) as w:
            root = ET.fromstring(w.read("word/document.xml"))
            lines = "\n".join(n.text or "" for n in root.iter(
                "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}t"))
            media = sorted((name for name in w.namelist() if name.startswith("word/media/")),
                           key=lambda name: int(re.search(r"image(\d+)", name)[1]))
            blobs = [w.read(name) for name in media]
    else:
        blobs, seen = [], set()
        with fitz.open(path) as pdf:
            lines = "\n".join(page.get_text() for page in pdf)
            for page in pdf:
                for image in page.get_images():
                    if image[0] not in seen:
                        seen.add(image[0])
                        blobs.append(pdf.extract_image(image[0])["image"])
    assert all(note in lines for note in notes)
    assert [lines.index(s) for s in labels] == sorted(lines.index(s) for s in labels)
    expected = []
    for filename in files:
        with Image.open(filename) as im:
            source = ImageOps.exif_transpose(im)
            expected.append((signature(source), source.width/source.height))
    photo_ids = []
    for blob in blobs:
        with Image.open(io.BytesIO(blob)) as im:
            assert not im.getexif() and b"PRIVATE-INSPECTOR-QA" not in blob
            sig = signature(im)
            matches = [n for n, (ref, _) in enumerate(expected)
                       if max(abs(l-r) for l, r in zip(sig, ref)) < 27]
            if not matches:
                continue  # Plan overview or crop.
            assert len(matches) == 1
            n = matches[0]
            assert max(im.size) <= 1200 and abs(im.width/im.height-expected[n][1]) < .01
            photo_ids.append(n)
    assert photo_ids == list(range(len(files))), photo_ids


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        super().end_headers()


def run(build):
    with tempfile.TemporaryDirectory() as temp, sync_playwright() as pw, ExitStack() as done:
        temp = Path(temp)
        files = sample(temp)
        notes = ["QA joint A notes", "QA pillar B notes"]
        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(build.resolve())))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        done.callback(srv.server_close)
        done.callback(srv.shutdown)
        browser = pw.chromium.launch(executable_path=os.getenv("CHROMIUM_PATH") or shutil.which("chromium"),
                                     args=["--force-renderer-accessibility"])
        done.callback(browser.close)
        ctx = browser.new_context(viewport={"width": 1000, "height": 800}, accept_downloads=True)
        ctx.add_init_script("delete window.showSaveFilePicker")
        page = ctx.new_page()
        page.set_default_timeout(35000)
        crashes = []
        page.on("crash", lambda _: crashes.append(True))
        def semantics():
            page.wait_for_selector("flutter-view", timeout=90000)
            ctl = page.locator("flt-semantics-placeholder")
            if ctl.count():
                ctl.first.evaluate("(e)=>e.click()")
        def btn(name):
            return page.get_by_role("button", name=name, exact=True).last
        page.goto(f"http://127.0.0.1:{srv.server_port}/")
        semantics()
        btn("Try a sample drawing").click()
        page.get_by_text("Tap the drawing to start an observation.", exact=True).wait_for()
        page.wait_for_function("navigator.serviceWorker.controller !== null", timeout=90000)
        for i, (x, y) in enumerate([(370, 240), (540, 300)]):
            box = page.get_by_role("textbox", name=re.compile("^Observation")).last
            for attempt in range(5):
                page.mouse.click(x, y)
                try:
                    box.wait_for(timeout=2500)
                    break
                except Exception:
                    if attempt == 4:
                        raise
            box.click()
            rect = box.bounding_box()
            if rect:
                page.mouse.click(rect["x"]+rect["width"]/2, rect["y"]+rect["height"]/2)
            active = page.locator("textarea:not([readonly]):not([disabled])").last
            active.wait_for(state="attached", timeout=7000)
            active.fill(notes[i], force=True)
            assert active.input_value() == notes[i]
            for filename in (files[:2] if i == 0 else files[2:]):
                with page.expect_file_chooser() as chooser:
                    btn("Add photo").click()
                chooser.value.set_files(filename)
                page.wait_for_function("""()=>[...document.querySelectorAll('[role=button]')].some(
                    e=>e.textContent.includes('Done') && e.getAttribute('aria-disabled')!=='true')""")
            btn("Done").click()
            page.get_by_text(f"Observation {i+1} saved on this device", exact=True).last.wait_for()
        ctx.set_offline(True)
        page.reload()
        semantics()
        options = btn("Draft options")
        options.click()
        page.get_by_role("menuitem", name="Back up inspection").click()
        with page.expect_download() as downloaded:
            btn("Save backup").click()
        backup = temp / "original.iab"
        downloaded.value.save_as(backup)
        data = backup.read_bytes()
        assert hashlib.sha256(data[:-32]).digest() == data[-32:]
        offset = 4 + int.from_bytes(data[:4], "big")
        manifest = json.loads(data[4:offset])
        assert [pin["note"] for pin in manifest["pins"]] == notes
        plan = (build / "assets/assets/training-sheet.pdf").read_bytes()
        assert data[offset:-32] == plan + b"".join(f.read_bytes() for f in files)
        options.click()
        page.get_by_role("menuitem", name="Delete draft").click()
        btn("Delete draft").click()
        page.get_by_text("No drafts yet", exact=False).wait_for()
        with page.expect_file_chooser() as picker:
            btn("Restore backup").click()
        picker.value.set_files(backup)
        restored = page.get_by_role("button", name=re.compile(r"Training drawing\.pdf.*2 observations"))
        restored.wait_for()
        page.reload()
        semantics()
        restored.click()
        btn("2 observations").wait_for()
        print("PASS: offline backup, deletion, restore as a new draft and reload", flush=True)
        for n, ext in enumerate(["pdf", "docx", "pdf", "docx"]):
            started = time.monotonic()
            btn("Export report").click()
            btn("Prepare draft").wait_for()
            if ext == "docx":
                page.get_by_role("radio", name=re.compile(r"^Editable Word")).click()
            btn("Prepare draft").click()
            save = btn("Save "+ext.upper())
            save.wait_for(timeout=120000)
            with page.expect_download(timeout=30000) as dl:
                save.click()
            out = temp / f"draft-{n}.{ext}"
            dl.value.save_as(out)
            inspect(out, files, notes)
            page.get_by_text("Export inspection", exact=True).last.wait_for(state="hidden")
            assert not crashes
            print(f"PASS {n+1} {ext.upper()} {time.monotonic()-started:.2f}s, {out.stat().st_size} bytes", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    run(parser.parse_args().build)
