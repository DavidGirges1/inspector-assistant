"""Browser boundary test, not a Flutter app or physical-iPhone acceptance test.

python3 tool/offline/test_web_local_files.py [webkit|chromium]
"""
import hashlib
import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright

SCRIPT = Path(__file__).resolve().parents[2] / 'web' / 'local-files.js'
DATA = bytes([0, 10, 31, 127, 128, 250, 255])
CASES = {
    'iab': 'application/octet-stream',
    'pdf': 'application/pdf',
    'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
}


class Site(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == '/local-files.js':
            body, mime = SCRIPT.read_bytes(), 'text/javascript'
        elif self.path == '/':
            body, mime = b"""<!doctype html><script src="/local-files.js"></script>
<button id="save" onclick="inspectorLocalFiles.download(testName,testMime,new Uint8Array([0,10,31,127,128,250,255]))">Save to Files</button>""", 'text/html'
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def run(engine, origin, temp):
    with sync_playwright() as pw:
        browser_type = getattr(pw, engine)
        if engine == 'chromium':
            browser = browser_type.launch(executable_path=os.getenv('CHROMIUM_PATH') or None)
        else:
            browser = browser_type.launch(executable_path=browser_type.executable_path)
        try:
            context = browser.new_context(accept_downloads=True)
            page = context.new_page()
            page.goto(origin)
            context.set_offline(True)
            actual = page.evaluate('() => inspectorLocalFiles.persistence(false)')
            assert actual is None or isinstance(actual, bool)
            # Deterministic cases: absent API, denied request, explicit grant, rejected API.
            for scenario, expected in [
                ('undefined', [None, None]),
                ('({persisted: async () => false, persist: async () => false})', [False, False]),
                ('({persisted: async () => false, persist: async () => true})', [False, True]),
                ('({get persist() {throw Error("blocked")}, persisted() {throw Error("blocked")}})', [None, None]),
            ]:
                page.evaluate(f"Object.defineProperty(navigator,'storage',{{configurable:true,value:{scenario}}})")
                result = page.evaluate("""async () => [
                    await inspectorLocalFiles.persistence(false),
                    await inspectorLocalFiles.persistence(true)
                ]""")
                assert result == expected, (scenario, result)
            page.evaluate("""() => {
                window.cleanupJobs = []; window.revocations = 0;
                const timer = window.setTimeout.bind(window), revoke = URL.revokeObjectURL.bind(URL);
                window.setTimeout = (fn, delay, ...args) => delay === 60000
                    ? cleanupJobs.push(fn) : timer(fn,delay,...args);
                URL.revokeObjectURL = url => { revocations++; revoke(url) };
            }""")
            for i, (extension, mime) in enumerate(CASES.items()):
                name = f'synthetic.{extension}'
                page.evaluate('([name,mime])=>{window.testName=name;window.testMime=mime}', [name, mime])
                with page.expect_download() as download_info:
                    page.get_by_role('button', name='Save to Files').click()
                download = download_info.value
                assert download.suggested_filename == name
                path = Path(temp, name)
                download.save_as(path)
                assert hashlib.sha256(path.read_bytes()).digest() == hashlib.sha256(DATA).digest()
                assert page.evaluate('revocations') == i
                assert page.evaluate('cleanupJobs.length') == 1
                page.evaluate('cleanupJobs.shift()()')
                assert page.evaluate('revocations') == i + 1
            print(f'{engine} {browser.version}: offline byte-for-byte .iab/.pdf/.docx downloads; '
                  f'delayed URL cleanup; four persistence outcomes; real persisted()={actual}')
        finally:
            browser.close()


def main():
    server = ThreadingHTTPServer(('127.0.0.1', 0), Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with TemporaryDirectory() as temp:
            for engine in sys.argv[1:] or ['webkit', 'chromium']:
                if engine not in ('webkit', 'chromium'):
                    raise SystemExit('Choose webkit or chromium.')
                run(engine, f'http://127.0.0.1:{server.server_port}/', temp)
    finally:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
