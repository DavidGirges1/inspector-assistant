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
    reg = (TOOL.parent / "web" / "flutter_bootstrap.js").read_text().split("{{flutter_build_config}}", 1)[1]
    loader = "const _flutter = {loader: {load: () => {const s=document.createElement('script');s.src='main.dart.js';document.head.append(s);}}};\n"
    (root / "flutter_bootstrap.js").write_text(loader + reg)
    (root / "index.html").write_text('<div id="inspection-start"><span>Opening</span><button id="inspection-retry" hidden>Try again</button></div><p id="result"></p><script src="flutter_bootstrap.js"></script>')
    (root / "main.dart.js").write_text(f'document.querySelector("#result").textContent = "{marker}";')
    for file in ("sqlite3.wasm", "drift_worker.js", "private.pdf", "photo.jpg", "api/visits", "assets/uploads/note.pdf"):
        (root / file).parent.mkdir(parents=True, exist_ok=True)
        (root / file).write_bytes(b"synthetic fixture bytes")
    for asset in ("training-sheet.pdf", "report/DejaVuSans.ttf", "report/FONT-LICENSE.txt"):
        dest = root / "assets" / "assets" / asset
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(TOOL.parent / "assets" / asset, dest)
    (root / "assets/assets/field.pdf").write_bytes(b"private synthetic drawing")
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
        manifest = root / "assets/FontManifest.json"
        valid_fonts = manifest.read_text()
        manifest.write_text('[{"family":"Roboto","fonts":[{"asset":"fonts/unsealed/other.ttf"}]}]')
        try:
            seal(root)
        except ValueError as exc:
            assert "font manifest references unsealed assets" in str(exc)
        else:
            raise AssertionError("release accepted a font that would disappear offline")
        manifest.write_text(valid_fonts)
        print("PASS: release rejects a visible font unavailable to offline browsers", flush=True)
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
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            cached = page.evaluate("""async () => {
              const other = await caches.open('other-app-kept'); await other.put('/keep', new Response('ok'));
              for (const path of ['private.pdf','photo.jpg','api/visits','assets/uploads/note.pdf','assets/assets/field.pdf','index.html?x=1']) {
                const r=await fetch(path); if (!r.ok) throw Error('fixture route');
              }
              const own = (await caches.keys()).filter(k=>k.startsWith('inspector-shell:'));
              return Promise.all((await (await caches.open(own[0])).keys()).map(r=>new URL(r.url).pathname.replace('/field','')));
            }""")
            assert sorted(cached) == sorted(["/index.html","/main.dart.js","/drift_worker.js","/sqlite3.wasm","/flutter_bootstrap.js","/assets/FontManifest.json",
                "/assets/assets/training-sheet.pdf","/assets/assets/report/DejaVuSans.ttf","/assets/assets/report/FONT-LICENSE.txt"])
            print("PASS: installed release and exact static cache only", flush=True)
            stop(http)
            http = None
            browser.close()
            browser = playwright.chromium.launch_persistent_context(profile, **launch)
            page = browser.pages[0]
            page.goto(url)
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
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
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            print("PASS: checksum mismatch rejected; last good release kept", flush=True)

            fixture(root, "B")
            page.evaluate("""async () => {const r=await navigator.serviceWorker.ready; await r.update();}""")
            page.wait_for_function("async () => !!(await navigator.serviceWorker.ready).waiting")
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            # Legacy A still has a forced-restart command. New waiting workers
            # must reject it even if an idle/suspended peer sent no heartbeat.
            peer = browser.new_page()
            peer.goto(url)
            peer.wait_for_function("document.querySelector('#result').textContent==='A'")
            page.wait_for_function("async () => !!(await navigator.serviceWorker.ready).waiting")
            page.evaluate("""async () => {
                for(let i=0;i<200;i++) {
                  const w=(await navigator.serviceWorker.getRegistration()).waiting;
                  if(w) {w.postMessage({type:'SKIP_WAITING'});return;}
                  await new Promise(r=>setTimeout(r,50));
                }
                throw Error('No waiting worker to challenge');
            }""")
            page.wait_for_timeout(750)
            page.wait_for_function("async () => !!(await navigator.serviceWorker.getRegistration()).waiting")
            peer.wait_for_function("document.querySelector('#result').textContent==='A'")
            page.evaluate("() => window.__inspectorShell.applyUpdate()")
            page.wait_for_timeout(750)
            page.wait_for_function("async () => !!(await navigator.serviceWorker.getRegistration()).waiting")
            peer.close()
            # Even sole-tab manual activation would race new window creation.
            page.evaluate("""async () => {
                for(let i=0;i<200;i++) {
                  const w=(await navigator.serviceWorker.getRegistration()).waiting;
                  if(w) {w.postMessage({type:'SKIP_WAITING'});return;}
                  await new Promise(r=>setTimeout(r,50));
                }
                throw Error('No waiting worker to challenge');
            }""")
            page.wait_for_timeout(750)
            page.wait_for_function("async () => !!(await navigator.serviceWorker.getRegistration()).waiting")
            print("PASS: legacy and current activation commands cannot replace active or sole clients", flush=True)
            # Supersede B with an intact C while A remains controlled. A's
            # watcher must never claim activation or display a stale B receipt.
            prior_waiting = page.evaluate("() => window.__inspectorShell.getState().waitingVersion")
            final_hash = fixture(root, "C")[2]
            page.evaluate("() => window.__inspectorShell.checkForUpdates(true)")
            page.wait_for_function("v => window.__inspectorShell.getState().waitingVersion === v", arg=final_hash)
            assert prior_waiting != final_hash
            assert page.evaluate("() => window.__inspectorShell.getState().error") is None
            assert page.locator('#result').inner_text() == 'A'
            page.evaluate("""async () => {
                for(let i=0;i<200;i++) {
                  const w=(await navigator.serviceWorker.getRegistration()).waiting;
                  if(w) {w.postMessage({type:'SKIP_WAITING'});return;}
                  await new Promise(r=>setTimeout(r,50));
                }
                throw Error('No waiting worker to challenge');
            }""")
            # Deliberately bypass A's cache for a new navigation. The fresh C
            # bootstrap cannot load C while A is still in control, nor may it
            # execute unverified network payload merely because it is online.
            hard = browser.new_page()
            session = browser.new_cdp_session(hard)
            session.send('Network.enable')
            session.send('Network.setBypassServiceWorker', {'bypass': True})
            hard.goto(url)
            hard.wait_for_function("""() => {
                const s=window.__inspectorShell?.getState();
                return s && !s.offlineReady && s.state === 'error';
            }""")
            assert hard.locator('#result').inner_text() == ''
            hard.close()
            print('PASS: newest waiting receipt replaces stale one; forced network navigation cannot open an unverified runtime', flush=True)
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
            page.wait_for_function("document.querySelector('#result').textContent==='C'")
            page.wait_for_function("async () => (await caches.keys()).filter(k=>k.startsWith('inspector-shell:')).length === 1")
            assert page.evaluate("caches.has('other-app-kept')")
            print("PASS: next launch activated newest intact release C; unrelated caches untouched", flush=True)
        finally:
            browser.close()
            if http is not None:
                stop(http)


if __name__ == "__main__":
    run()
