#!/usr/bin/env python3
"""Exercise an actual browser manifest request under the pilot's HTTP Basic gate.

Chromium CDP supplies a manifest consumer; a page-level fetch() would have
different credential defaults and can pass while installation is broken.
Only loopback, static shipped HTML, and synthetic disposable credentials.
"""
import base64
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import tempfile
import threading

from playwright.sync_api import sync_playwright

WEB = Path(__file__).resolve().parents[2] / 'web'


class Gate(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        expected = 'Basic ' + base64.b64encode(b'local:fixture').decode()
        authenticated = self.headers.get('Authorization') == expected
        if self.path == '/pilot/manifest.json':
            self.server.manifest_requests.append(authenticated)
        if not authenticated:
            self.send_response(401)
            self.send_header('WWW-Authenticate', 'Basic realm="Fixture"')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        super().do_GET()


def run():
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as p:
        root = Path(tmp)
        static = root / 'pilot'
        static.mkdir()
        html = (WEB / 'index.html').read_text().replace('$FLUTTER_BASE_HREF', '/pilot/')
        (static / 'index.html').write_text(html)
        shutil.copyfile(WEB / 'manifest.json', static / 'manifest.json')
        (static / 'flutter_bootstrap.js').write_text('/* app not needed for install metadata */')
        http = ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Gate, directory=str(root)))
        http.manifest_requests = []
        threading.Thread(target=http.serve_forever, daemon=True).start()
        try:
            browser = p.chromium.launch(executable_path=os.getenv('CHROMIUM_PATH') or shutil.which('chromium'))
            ctx = browser.new_context(http_credentials={'username': 'local', 'password': 'fixture'})
            page = ctx.new_page()
            page.goto(f'http://127.0.0.1:{http.server_port}/pilot/')
            manifest = ctx.new_cdp_session(page).send('Page.getAppManifest')
            assert manifest['data'], 'Browser failed to fetch the private install manifest'
            assert json.loads(manifest['data']) == json.loads((WEB / 'manifest.json').read_text())
            assert any(http.manifest_requests), 'No authenticated browser manifest request'
            browser.close()
        finally:
            http.shutdown()
            http.server_close()
        print('PASS: browser fetched the full authenticated same-origin install manifest')


if __name__ == '__main__':
    run()
