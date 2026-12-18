#!/usr/bin/env python3
"""Browser regression for an Inspector static release. Requires Playwright + Chromium."""
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import shutil
import sys
import tempfile
import threading

from playwright.sync_api import sync_playwright

TOOL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL))
from seal_web import seal


class Handler(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


class Server(ThreadingHTTPServer):
    allow_reuse_address = True


def serve(root, port=0):
    http = Server(("127.0.0.1", port), functools.partial(Handler, directory=root))
    threading.Thread(target=http.serve_forever, daemon=True).start()
    return http


def stop(http):
    http.shutdown()
    http.server_close()


def fixture(root, marker):
    reg = (TOOL.parent / "web" / "flutter_bootstrap.js").read_text().split("_flutter.loader.load();", 1)[1]
    (root / "flutter_bootstrap.js").write_text(reg)
    (root / "index.html").write_text('<p id="result"></p><script src="main.dart.js"></script><script src="flutter_bootstrap.js"></script>')
    (root / "main.dart.js").write_text(f'document.querySelector("#result").textContent = "{marker}";')
    for file in ("sqlite3.wasm", "drift_worker.js", "private.pdf", "photo.jpg", "api/visits", "assets/uploads/note.pdf"):
        (root / file).parent.mkdir(parents=True, exist_ok=True)
        (root / file).write_bytes(b"synthetic fixture bytes")
    manifest = root / "assets/FontManifest.json"
    manifest.write_text('[{"family":"Roboto","fonts":[]}]')  # fixture has no render engine
    return seal(root)


def run():
    with tempfile.TemporaryDirectory() as tmp, sync_playwright() as playwright:
        webroot = Path(tmp) / "static"
        root = webroot / "field"
        root.mkdir(parents=True)
        (webroot / "observer.html").write_text("Outside the application scope")
        profile = Path(tmp) / "profile"
        dist = fixture(root, "A")
        assert dist == seal(root)  # Re-sealing is deterministic.
        http = serve(webroot)
        port = http.server_port
        url = f"http://127.0.0.1:{port}/field/"
        launch = dict(headless=True, executable_path=os.getenv("CHROMIUM_PATH") or shutil.which("chromium"))
        browser = playwright.chromium.launch_persistent_context(profile, **launch)
        try:
            page = browser.pages[0]
            page.goto(url)
            page.wait_for_function("navigator.serviceWorker.controller !== null")
            assert page.locator("#result").inner_text() == "A"
            cached = page.evaluate("""async () => {
              const other = await caches.open('other-app-kept'); await other.put('/keep', new Response('ok'));
              for (const path of ['private.pdf','photo.jpg','api/visits','assets/uploads/note.pdf','index.html?x=1']) {
                const r=await fetch(path); if (!r.ok) throw Error('fixture route');
              }
              const own = (await caches.keys()).filter(k=>k.startsWith('inspector-shell:'));
              return Promise.all((await (await caches.open(own[0])).keys()).map(r=>new URL(r.url).pathname.replace('/field','')));
            }""")
            assert sorted(cached) == sorted(["/index.html","/main.dart.js","/drift_worker.js","/sqlite3.wasm","/flutter_bootstrap.js","/assets/FontManifest.json"])
            print("PASS: installed release and exact static cache only", flush=True)
            stop(http)
            http = None
            browser.close()
            browser = playwright.chromium.launch_persistent_context(profile, **launch)
            page = browser.pages[0]
            page.goto(url)
            assert page.locator("#result").inner_text() == "A"
            assert not page.evaluate("""async () => {
              try {return (await fetch('private.pdf')).ok;} catch(_) {return false;}
            }""")
            print("PASS: cold offline restart (server stopped); private file unavailable", flush=True)

            http = serve(webroot, port)
            fixture(root, "broken")
            (root / "main.dart.js").write_text("/* stale release file */")
            page.evaluate("""async () => {const r=await navigator.serviceWorker.ready;
              window.updateOutcome='pending';
              r.addEventListener('updatefound',()=>{const w=r.installing;w.addEventListener('statechange',()=>{
                window.updateOutcome=w.state;
              });},{once:true}); await r.update();
            }""")
            page.wait_for_function("window.updateOutcome === 'redundant'")
            page.reload()
            assert page.locator("#result").inner_text() == "A"
            print("PASS: checksum mismatch rejected; last good release kept", flush=True)

            fixture(root, "B")
            page.evaluate("""async () => {const r=await navigator.serviceWorker.ready; await r.update();}""")
            page.wait_for_function("async () => !!(await navigator.serviceWorker.ready).waiting")
            assert page.locator("#result").inner_text() == "A"
            # Observe natural activation from a same-origin tab outside the app scope.
            observer = browser.new_page()
            observer.goto(f"http://127.0.0.1:{port}/observer.html")
            assert observer.evaluate("navigator.serviceWorker.controller === null")
            page.close()
            observer.wait_for_function("""async (url) => {
              const reg=await navigator.serviceWorker.getRegistration(url);
              return reg?.active?.state === 'activated' && !reg.installing && !reg.waiting;
            }""", arg=url)
            browser.close()
            browser = playwright.chromium.launch_persistent_context(profile, **launch)
            page = browser.pages[0]
            page.goto(url)
            assert page.locator("#result").inner_text() == "B"
            page.wait_for_function("async () => (await caches.keys()).filter(k=>k.startsWith('inspector-shell:')).length === 1")
            assert page.evaluate("caches.has('other-app-kept')")
            print("PASS: next launch activated intact release B; unrelated caches untouched", flush=True)
        finally:
            browser.close()
            if http is not None:
                stop(http)


if __name__ == "__main__":
    run()
