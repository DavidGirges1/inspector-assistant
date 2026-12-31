#!/usr/bin/env python3
"""Real-browser synthetic shell regression; select chromium (default) or webkit."""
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

    def do_GET(self):
        # Hold a synthetic repair open so the test can reproduce another
        # cache entry disappearing before the earlier repair completes.
        gate = getattr(self.server, "repair_gate", None)
        if gate and self.path == "/field/sqlite3.wasm":
            gate[0].set()
            gate[1].wait(10)
        super().do_GET()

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
    # The real app ships a local JS adapter; this fixture only needs to prove
    # it executes after the exact controlling worker passes the boot gate.
    (root / "local-files.js").write_text("window.__localFilesBooted = !!navigator.serviceWorker.controller;")
    shutil.copyfile(TOOL.parent / "web/manifest.json", root / "manifest.json")
    shutil.copytree(TOOL.parent / "web/icons", root / "icons", dirs_exist_ok=True)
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
        icon = root / "icons/Icon-512.png"
        good_icon = icon.read_bytes()
        icon.unlink()
        try:
            seal(root)
        except ValueError as exc:
            assert "unsealed icons" in str(exc)
        else:
            raise AssertionError("release accepted an incomplete Home Screen icon list")
        icon.write_bytes(good_icon)
        print("PASS: release rejects an unsealed font or missing Home Screen icon", flush=True)
        assert dist == seal(root)  # Re-sealing is deterministic.
        http = serve(webroot)
        port = http.server_port
        url = f"http://127.0.0.1:{port}/field/"
        name = os.getenv("INSPECTOR_TEST_BROWSER", "chromium")
        if name not in {"chromium", "webkit"}:
            raise ValueError("Set INSPECTOR_TEST_BROWSER to chromium or webkit")
        engine = getattr(playwright, name)
        executable = ((os.getenv("CHROMIUM_PATH") or shutil.which("chromium")) if name == "chromium"
                      else os.getenv("WEBKIT_PATH", engine.executable_path))
        launch = dict(headless=True, executable_path=executable)
        if name == "webkit":
            launch.update(viewport={"width": 390, "height": 844}, is_mobile=True,
                          has_touch=True, device_scale_factor=3)
        def open_profile():
            b = engine.launch_persistent_context(profile, **launch)
            return b, b.pages[0] if b.pages else b.new_page()
        browser, page = open_profile()
        try:
            page.goto(url)
            page.wait_for_function("navigator.serviceWorker.controller !== null")
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            assert page.evaluate("window.__localFilesBooted") is True
            assert page.evaluate("""async () => {
              const m = await (await fetch('manifest.json')).json();
              return m.display === 'standalone' && ['id','scope','start_url'].every(k =>
                new URL(m[k], new URL('manifest.json',location)).href === location.href);
            }""")
            cached = page.evaluate("""async () => {
              const other = await caches.open('other-app-kept'); await other.put('/keep', new Response('ok'));
              for (const path of ['private.pdf','photo.jpg','api/visits','assets/uploads/note.pdf','assets/assets/field.pdf','index.html?x=1']) {
                const r=await fetch(path); if (!r.ok) throw Error('fixture route');
              }
              const own = (await caches.keys()).filter(k=>k.startsWith('inspector-shell:'));
              return Promise.all((await (await caches.open(own[0])).keys()).map(r=>new URL(r.url).pathname.replace('/field','')));
            }""")
            assert sorted(cached) == sorted(["/index.html","/local-files.js","/main.dart.js","/drift_worker.js","/sqlite3.wasm","/flutter_bootstrap.js","/manifest.json","/assets/FontManifest.json",
                "/icons/Icon-192.png","/icons/Icon-512.png","/icons/Icon-maskable-192.png","/icons/Icon-maskable-512.png",
                "/assets/assets/training-sheet.pdf","/assets/assets/report/DejaVuSans.ttf","/assets/assets/report/FONT-LICENSE.txt"])
            print("PASS: installed release and exact static cache only", flush=True)
            stop(http)
            http = None
            browser.close()
            browser, page = open_profile()
            page.goto(url)
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            assert not page.evaluate("""async () => {
              try {return (await fetch('private.pdf')).ok;} catch(_) {return false;}
            }""")
            print("PASS: cold offline restart (server stopped); private file unavailable", flush=True)

            # Simulated partial storage loss: do not touch inspection storage.
            assert page.evaluate("""async () => {const own=(await caches.keys()).find(k=>k.startsWith('inspector-shell:'));
              return (await caches.open(own)).delete(new URL('sqlite3.wasm', location)); }""")
            page.reload()
            page.wait_for_function("window.__inspectorShell?.getState().state === 'error'")
            assert not page.evaluate("window.__inspectorShell.getState().offlineReady")
            assert "incomplete" in page.locator('#inspection-start').inner_text()
            assert not page.locator('#result').inner_text()
            assert page.evaluate("window.__localFilesBooted === undefined") is True
            print("PASS: missing database engine while server is offline blocks false readiness and startup", flush=True)

            # A changed or partial server cannot repair the old shell with mismatched bytes.
            original_wasm = (root / 'sqlite3.wasm').read_bytes()
            (root / 'sqlite3.wasm').write_bytes(b'incomplete server bytes')
            http = serve(webroot, port)
            page.reload()
            page.wait_for_function("window.__inspectorShell?.getState().state === 'error'")
            assert not page.evaluate("window.__inspectorShell.getState().offlineReady")
            assert not page.locator('#result').inner_text()
            (root / 'sqlite3.wasm').write_bytes(original_wasm)
            triggered, resume = threading.Event(), threading.Event()
            http.repair_gate = (triggered, resume)
            page.locator('#inspection-retry').click()
            assert triggered.wait(8), "repair did not request the scenario asset"
            try:
                assert page.evaluate("""async () => {const own=(await caches.keys()).find(k=>k.startsWith('inspector-shell:'));
                  return (await caches.open(own)).delete(new URL('drift_worker.js', location)); }""")
            finally:
                http.repair_gate = None
                resume.set()
            page.wait_for_function("window.__inspectorShell?.getState().state === 'error'")
            assert not page.evaluate("window.__inspectorShell.getState().offlineReady")
            assert not page.locator('#result').inner_text()
            print("PASS: concurrent loss of another asset during repair does not produce a readiness receipt", flush=True)
            page.locator('#inspection-retry').click()
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            assert page.evaluate("""async () => {const own=(await caches.keys()).find(k=>k.startsWith('inspector-shell:'));
              return !!(await (await caches.open(own)).match(new URL('sqlite3.wasm',location))); }""")
            print("PASS: mismatched repair is refused; exact missing asset is restored on reconnect and retry", flush=True)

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
            # Reconnection shortly after the previous check must stage the
            # valid release automatically without a manual update call.
            page.evaluate("window.dispatchEvent(new Event('online'))")
            page.wait_for_function("async () => !!(await navigator.serviceWorker.ready).waiting")
            page.wait_for_function("document.querySelector('#result').textContent==='A'")
            page.wait_for_function("() => !!window.__inspectorShell.getState().waitingVersion")
            waiting_sha = page.evaluate("window.__inspectorShell.getState().waitingVersion")
            assert page.evaluate("""async (v) => {const key=(await caches.keys()).find(k=>k.endsWith(':'+v));
                return (await caches.open(key)).delete(new URL('sqlite3.wasm',location));
            }""", waiting_sha)
            triggered, resume = threading.Event(), threading.Event()
            http.repair_gate = (triggered, resume)
            # A healthy A must start even while B's repair is paused on network.
            fresh = browser.new_page()
            try:
                fresh.goto(url)
                assert triggered.wait(8)
                fresh.wait_for_function("document.querySelector('#result').textContent==='A'", timeout=5000)
                assert fresh.evaluate("window.__inspectorShell.getState().offlineReady")
            finally:
                http.repair_gate = None
                resume.set()
            fresh.wait_for_function("v => window.__inspectorShell.getState().waitingVersion === v",arg=waiting_sha)
            fresh.close()
            print("PASS: missing waiting asset repairs in background; healthy A starts without waiting for B", flush=True)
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
            if name == 'chromium':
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
            else:
                print("PASS: newest waiting receipt; hard bypass not applicable (Chromium CDP-only check)", flush=True)
            # A still has old clients, but C has been fully staged. A new A
            # launch with an evicted, version-specific asset cannot use C's
            # bytes or displace an open inspection. Give a usable recovery step.
            assert page.evaluate("""async () => {
              const version=window.__inspectorShell.getState().version;
              const own=(await caches.keys()).find(k=>k.endsWith(':'+version));
              return (await caches.open(own)).delete(new URL('main.dart.js',location));
            }""")
            recovery = browser.new_page()
            recovery.goto(url)
            recovery.wait_for_function("window.__inspectorShell?.getState().state === 'error'")
            status = recovery.evaluate("window.__inspectorShell.getState()")
            assert not status["offlineReady"] and status["waitingVersion"] == final_hash
            assert "close all Inspector" in recovery.locator('#inspection-start').inner_text()
            assert recovery.locator('#result').inner_text() == ''
            assert page.locator('#result').inner_text() == 'A', 'old workspace must not reload'
            recovery.close()
            print("PASS: damaged old shell + complete waiting update offers safe close/reopen without replacing open work", flush=True)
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
            browser, page = open_profile()
            page.goto(url)
            page.wait_for_function("document.querySelector('#result').textContent==='C'")
            page.wait_for_function("async () => (await caches.keys()).filter(k=>k.startsWith('inspector-shell:')).length === 1")
            assert page.evaluate("caches.has('other-app-kept')")
            print("PASS: next launch activated newest intact release C; unrelated caches untouched", flush=True)

            # Installed waiting D is partially evicted AFTER its verification.
            # Browser activates it when C's last tab closes; cleanup must not
            # throw away complete C, and interrupted D must not claim readiness.
            sha_d = fixture(root, 'D')[2]
            observer = browser.new_page()
            observer.goto(f"http://127.0.0.1:{port}/observer.html")
            page.evaluate("() => window.__inspectorShell.checkForUpdates(true)")
            page.wait_for_function("v => window.__inspectorShell.getState().waitingVersion === v",arg=sha_d)
            stop(http)
            http = None
            assert observer.evaluate("""async v => {const key=(await caches.keys()).find(k=>k.endsWith(':'+v));
               return (await caches.open(key)).delete(new URL('/field/sqlite3.wasm',location)); }""", sha_d)
            page.close()
            observer.wait_for_function("""async url=>{const reg=await navigator.serviceWorker.getRegistration(url);
                return reg?.active?.state==='activated' && !reg.waiting && !reg.installing;}""", arg=url)
            assert observer.evaluate("""async v => (await caches.keys()).some(k=>k.endsWith(':'+v))""", final_hash)
            recovery = browser.new_page()
            recovery.goto(url)
            recovery.wait_for_function("window.__inspectorShell?.getState().state === 'error'")
            assert not recovery.evaluate("window.__inspectorShell.getState().offlineReady")
            print("PASS: natural activation of incomplete offline D retains C cache and never opens the editor", flush=True)
        finally:
            browser.close()
            if http is not None:
                stop(http)


if __name__ == "__main__":
    run()
