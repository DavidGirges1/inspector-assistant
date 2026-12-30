"""A real sealed Flutter regression; no accounts, remote requests or private data.

CHROMIUM_PATH=/path/to/chromium python3 tool/offline/test_arabic_offline.py \
    build/web --output /tmp/inspector-arabic-review

Requires the same Playwright/Pillow environment as the report-download test.
Compare the captured register, list and editor images to verify Arabic shaping:
the automated check verifies preserved text, nonblank stable rendered regions,
and no external font attempts, not a language-wide visual gold standard.
"""
import argparse
from contextlib import ExitStack
from functools import partial
import hashlib
import http.server
import io
import json
import os
from pathlib import Path
import re
import shutil
import threading

from PIL import Image
from playwright.sync_api import sync_playwright

NAME = 'تفتيش المبنى – North bay.pdf'
NOTE = 'ملاحظة الموقع'


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def end_headers(self):
        self.send_header('Cache-Control', 'no-cache')
        self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
        self.send_header('Cross-Origin-Embedder-Policy', 'require-corp')
        super().end_headers()


def fixture(build, dest):
    # The bundled synthetic training drawing is pinned by the release sealer.
    pdf = (build / 'assets/assets/training-sheet.pdf').read_bytes()
    md = json.dumps({
        'format': 'inspector-1', 'name': NAME, 'pdf': len(pdf),
        'pins': [{'number': 1, 'page': 1, 'x': .48, 'y': .42,
                  'note': NOTE, 'photos': []}],
    }, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    raw = len(md).to_bytes(4, 'big') + md + pdf
    dest.write_bytes(raw + hashlib.sha256(raw).digest())


def run(build, out):
    out.mkdir(parents=True, exist_ok=True)
    backup = out / 'synthetic-arabic.iab'
    fixture(build, backup)
    attempts, failures, checks = [], [], []
    phase = 'initial'
    result = {'name': NAME, 'note': NOTE, 'external_requests': attempts,
              'browser_errors': failures, 'checks': checks}

    with sync_playwright() as pw, ExitStack() as done:
        srv = http.server.ThreadingHTTPServer(
            ('127.0.0.1', 0), partial(Handler, directory=str(build.resolve())))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        done.callback(srv.server_close)
        done.callback(srv.shutdown)
        addr = f'http://127.0.0.1:{srv.server_port}/'
        browser = pw.chromium.launch(
            executable_path=os.getenv('CHROMIUM_PATH') or shutil.which('chromium'),
            args=['--force-renderer-accessibility', '--enable-unsafe-swiftshader',
                  '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
                  '--disable-background-networking', '--disable-component-update'])
        done.callback(browser.close)
        result['chromium'] = browser.version
        ctx = browser.new_context(viewport={'width': 390, 'height': 844},
                                  device_scale_factor=1, has_touch=True)
        done.callback(ctx.close)

        def guard(route):
            if route.request.url.startswith(addr):
                route.continue_()
            else:
                route.abort()

        ctx.route(re.compile(r'^https?://'), guard)
        ctx.on('request', lambda req: attempts.append({
            'phase': phase, 'url': req.url,
        }) if req.url.startswith(('https://', 'http://'))
              and not req.url.startswith(addr) else None)

        def open_page():
            page = ctx.new_page()
            page.set_default_timeout(20000)
            page.on('pageerror', lambda e: failures.append(str(e)))
            page.goto(addr)
            page.wait_for_selector('flutter-view', timeout=90000)
            ctl = page.locator('flt-semantics-placeholder')
            if ctl.count():
                ctl.first.evaluate('(e) => e.click()')
            page.wait_for_function('navigator.serviceWorker.controller !== null',
                                   timeout=90000)
            return page

        def button(page, label):
            return page.get_by_role('button', name=label,
                                    exact=isinstance(label, str)).last

        def capture(page, label, witness=None):
            page.mouse.move(388, 842)
            page.wait_for_timeout(700)
            prefix = out / f'{phase}-{label}'
            page.screenshot(path=str(prefix.with_suffix('.png')),
                            animations='disabled')
            aria = page.locator('body').aria_snapshot()
            prefix.with_suffix('.aria.txt').write_text(aria, encoding='utf-8')
            if witness is not None:
                rect = witness.bounding_box()
                assert rect and rect['width'] > 40 and rect['height'] > 15
                buf = page.screenshot(clip=rect, animations='disabled')
                prefix.with_name(prefix.name + '-pixels.png').write_bytes(buf)
                with Image.open(io.BytesIO(buf)) as image:
                    gray = image.convert('L')
                    count = sum(gray.histogram()[:160])
                    assert count >= 50, f'blank pixel witness: {label}'
                    return image.convert('RGB').tobytes()
            return aria

        def review(page):
            row = button(page, re.compile('North bay', re.S))
            row.wait_for(timeout=60000)
            # Wait for the restore notification, so only stable content is cropped.
            page.wait_for_timeout(4300)
            row_pixels = capture(page, 'register', row)
            assert NAME in (out / f'{phase}-register.aria.txt').read_text()
            row.click()
            observations = button(page, re.compile(r'1 (note|observation)\b', re.I))
            observations.wait_for(timeout=60000)
            observations.click()
            note = button(page, re.compile(NOTE))
            note.wait_for()
            note_pixels = capture(page, 'observations', note)
            assert NOTE in (out / f'{phase}-observations.aria.txt').read_text()
            note.click()
            button(page, 'Add photo').wait_for()
            assert NOTE in capture(page, 'editor')
            button(page, 'Done').click()
            checks.append(f'{phase}: exact mixed filename and Arabic note in actual Flutter UI; '
                          'nonblank register/list pixel witnesses captured')
            return row_pixels, note_pixels

        try:
            phase = 'online-local-only'
            page = open_page()
            with page.expect_file_chooser() as choose:
                button(page, 'Restore backup').click()
            choose.value.set_files(backup)
            online = review(page)

            phase = 'offline-cold'
            ctx.set_offline(True)
            page.close()
            srv.shutdown()
            srv.server_close()  # The cache, not a live loopback server, must serve the app.
            page = open_page()
            offline = review(page)
            assert online == offline, 'register/list rendered regions changed after cold reopen'
            checks.append('cold offline register/list pixel witnesses byte-identical to initial render')
            assert not attempts, 'unexpected external requests (all blocked): ' + str(attempts)
            assert not failures, failures
            checks.append('zero external request attempts; zero browser runtime errors')
            print('\n'.join(checks), flush=True)
        finally:
            (out / 'rehearsal.json').write_text(
                json.dumps(result, indent=2, ensure_ascii=False), encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    run(args.build, args.output)
