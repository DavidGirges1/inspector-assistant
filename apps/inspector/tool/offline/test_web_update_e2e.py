#!/usr/bin/env python3
"""Actual two-build sealed Flutter update test (A is a genuine earlier release).

Checks interruption, cold offline A, real saved draft, automatic staging,
legacy SKIP_WAITING refusal with active and idle peers and sole tab, natural
activation, and cold offline B. Optionally restore a synthetic .iab and compare
its full backup bytes before/after. Never run this against a real browser profile.
"""
import argparse
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import shutil
import tempfile
import threading
import time
import re
import hashlib
import json

from playwright.sync_api import sync_playwright


class FaultState:
    fail_path = None


def make_handler(directory: Path, fault: FaultState):
    class IsolatedHandler(SimpleHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if fault.fail_path and self.path.split("?", 1)[0].endswith(fault.fail_path):
                self.send_response(503)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            super().do_GET()

        def end_headers(self):
            self.send_header("Cache-Control", "no-cache")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            super().end_headers()

    return functools.partial(IsolatedHandler, directory=str(directory))


class Server(ThreadingHTTPServer):
    allow_reuse_address = True


def start_server(directory: Path, fault: FaultState, port: int = 0):
    srv = Server(("127.0.0.1", port), make_handler(directory, fault))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def stop_server(srv):
    srv.shutdown()
    srv.server_close()


def swap_dir(src: Path, dst: Path):
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)


def run(build_a: Path, build_b: Path, ver_a: str, ver_b: str, backup: Path | None = None):
    chromium = os.getenv("CHROMIUM_PATH") or shutil.which("chromium")
    with tempfile.TemporaryDirectory(prefix="inspector-ab-") as tmp:
        tmp_path = Path(tmp)
        live = tmp_path / "live"
        profile = tmp_path / "profile"
        swap_dir(build_a, live)
        fault = FaultState()

        srv = start_server(live, fault)
        port = srv.server_port
        url = f"http://127.0.0.1:{port}/"
        print(f"Serving Build A ({ver_a}) on {url}", flush=True)

        with sync_playwright() as p:
            ctx = p.chromium.launch_persistent_context(
                str(profile),
                headless=True,
                executable_path=chromium,
                viewport={"width": 1280, "height": 840},
                accept_downloads=True,
                args=["--force-renderer-accessibility", "--enable-unsafe-swiftshader"],
            )
            try:
                ctx.add_init_script('delete window.showOpenFilePicker; delete window.showSaveFilePicker;')
                page = ctx.pages[0]
                page.goto(url, wait_until="load")
                page.wait_for_function("navigator.serviceWorker.controller !== null", timeout=60000)
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_a}' && window.__inspectorShell.getState().state === 'ready'",
                    timeout=30000,
                )
                st_a = page.evaluate("() => window.__inspectorShell.getState()")
                assert st_a["offlineReady"] is True, f"Build A not offline ready: {st_a}"
                assert st_a["waitingVersion"] == "", f"Build A should not have waiting worker: {st_a}"
                print(f"PASS 1: Build A ({ver_a}) installed & Offline ready", flush=True)
                def semantics(tab):
                    tab.wait_for_selector('flutter-view', timeout=90000)
                    placeholder = tab.locator('flt-semantics-placeholder')
                    if placeholder.count():
                        placeholder.first.evaluate('(e)=>e.click()')

                def button(tab, name):
                    return tab.get_by_role('button', name=name, exact=isinstance(name, str)).last

                def restored(tab):
                    return button(tab, re.compile('North bay.*framing study', re.I | re.S))

                def read_backup(tab, dest):
                    button(tab, 'Draft options').click()
                    tab.get_by_role('menuitem', name='Back up inspection').click()
                    with tab.expect_download() as result:
                        button(tab, 'Save backup').click()
                    result.value.save_as(dest)
                    raw = dest.read_bytes()
                    assert hashlib.sha256(raw[:-32]).digest() == raw[-32:]
                    end = 4 + int.from_bytes(raw[:4], 'big')
                    return json.loads(raw[4:end]), raw[end:-32]

                if backup is not None:
                    semantics(page)
                    page.evaluate('delete window.showOpenFilePicker; delete window.showSaveFilePicker')
                    with page.expect_file_chooser() as picker:
                        button(page, 'Restore backup').click()
                    picker.value.set_files(backup)
                    restored(page).wait_for(timeout=45000)
                    original = read_backup(page, tmp_path / 'before.iab')
                    assert len(original[0]['pins']) == 3
                    print('PASS: actual Flutter restore and backup of three synthetic observations, one photo and two-sheet drawing', flush=True)

                # Publish Build B, but interrupt B's download of main.dart.js at the server!
                swap_dir(build_b, live)
                fault.fail_path = "/main.dart.js"
                page.evaluate("() => window.__inspectorShell.checkForUpdates(true)")
                page.wait_for_function(
                    "() => window.__inspectorShell.getState().state === 'error'",
                    timeout=30000,
                )
                st_mid = page.evaluate("() => window.__inspectorShell.getState()")
                assert st_mid["waitingVersion"] == "", f"Interrupted download must not stage waiting SW: {st_mid}"
                assert st_mid["appVersion"] == ver_a, f"Working version must stay {ver_a}: {st_mid}"
                print("PASS 2: Interrupted Build B download rejected; Build A remains active", flush=True)
                fault.fail_path = None

                # Stop server -> cold reopen Build A OFFLINE
                stop_server(srv)
                srv = None
                ctx.close()
                ctx = p.chromium.launch_persistent_context(
                    str(profile),
                    headless=True,
                    executable_path=chromium,
                    viewport={"width": 1280, "height": 840},
                    accept_downloads=True,
                    args=["--force-renderer-accessibility", "--enable-unsafe-swiftshader"],
                )
                ctx.add_init_script('delete window.showOpenFilePicker; delete window.showSaveFilePicker;')
                page = ctx.pages[0]
                page.goto(url, wait_until="load")
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_a}'",
                    timeout=30000,
                )
                print(f"PASS 3: Cold offline reopen of Build A ({ver_a}) succeeded (server stopped)", flush=True)

                if backup is not None:
                    semantics(page)
                    restored(page).wait_for(timeout=45000)
                    print('PASS: original draft visible after rejected update and server-off restart', flush=True)

                # Restart server with Build B -> open tab 2 with a real editor.
                srv = start_server(live, fault, port)
                page2 = ctx.new_page()
                page2.goto(url, wait_until="load")
                page2.wait_for_function("() => Boolean(window.__inspectorShell)", timeout=30000)
                if backup is not None:
                    semantics(page2)
                    restored(page2).click()
                    button(page2, re.compile('3 (notes|observations)', re.I)).click()
                    button(page2, re.compile('Linear surface mark', re.I)).click()
                    page2.get_by_role('textbox', name=re.compile('Observation', re.I)).wait_for(timeout=30000)
                else:
                    page2.evaluate("() => window.__inspectorShell.setBusy(true)")

                # Trigger update check in tab 1 -> wait for Build B waiting SW
                page.evaluate("() => window.__inspectorShell.checkForUpdates(true)")
                page.wait_for_function(
                    "async () => Boolean((await navigator.serviceWorker.ready).waiting)",
                    timeout=60000,
                )
                page.wait_for_function(
                    f"() => window.__inspectorShell.getState().waitingAppVersion === '{ver_b}'",
                    timeout=15000,
                )
                st_wait = page.evaluate("() => window.__inspectorShell.getState()")
                assert st_wait["appVersion"] == ver_a, "Must NOT auto-switch under active tab!"
                print(f"PASS 4: Build B ({ver_b}) staged while Build A ({ver_a}) stays active", flush=True)

                # Actual published A's bridge may request SKIP_WAITING even
                # while another tab is idle or suspended. B must decline it.
                force = """async () => {
                    for(let i=0;i<200;i++) {
                        const w=(await navigator.serviceWorker.getRegistration()).waiting;
                        if(w) {w.postMessage({type:'SKIP_WAITING'});window.__inspectorShell.applyUpdate();return;}
                        await new Promise(resolve=>setTimeout(resolve,50));
                    }
                    throw Error('No waiting worker to challenge');
                }"""
                def assert_still_a(stage):
                    page.wait_for_timeout(1200)
                    page.wait_for_function("async () => !!(await navigator.serviceWorker.getRegistration()).waiting", timeout=20000)
                    assert page.evaluate("() => window.__inspectorShell.getState().appVersion") == ver_a, stage

                page.evaluate(force)
                assert_still_a('active peer')
                if backup is not None:
                    assert page2.get_by_role('textbox', name=re.compile('Observation', re.I)).is_visible()
                    button(page2, 'Done').click()
                else:
                    page2.evaluate("() => window.__inspectorShell.setBusy(false)")
                # A frozen peer sends no fresh heartbeat, but the browser still
                # knows about its controlled client. No TTL permits activation.
                session = ctx.new_cdp_session(page2)
                session.send('Page.setWebLifecycleState', {'state': 'frozen'})
                page.wait_for_timeout(13500)
                page.evaluate(force)
                assert_still_a('idle frozen peer past heartbeat timeout')
                session.send('Page.setWebLifecycleState', {'state': 'active'})
                page2.close()
                page.evaluate(force)
                assert_still_a('sole active app tab')
                print('PASS 5: legacy commands cannot force activation under editing, idle/frozen, or sole clients', flush=True)

                # Stop serving B before closing the last old client: activation
                # must already have every needed sealed asset and must not
                # depend on fetching live network bytes.
                # Stop server -> verify Build B cold-reopens offline with single cache
                stop_server(srv)
                srv = None
                ctx.close()
                ctx = p.chromium.launch_persistent_context(
                    str(profile),
                    headless=True,
                    executable_path=chromium,
                    viewport={"width": 1280, "height": 840},
                    accept_downloads=True,
                    args=["--force-renderer-accessibility", "--enable-unsafe-swiftshader"],
                )
                ctx.add_init_script('delete window.showOpenFilePicker; delete window.showSaveFilePicker;')
                page = ctx.pages[0]
                page.goto(url, wait_until="load")
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_b}'",
                    timeout=30000,
                )
                page.wait_for_function("() => window.__inspectorShell.getState().state === 'ready'")
                if backup is not None:
                    semantics(page)
                    page.evaluate('delete window.showSaveFilePicker')
                    restored(page).wait_for(timeout=45000)
                    after = read_backup(page, tmp_path / 'after.iab')
                    assert after == original, 'Update changed original note metadata or private file bytes'
                    print('PASS: real post-update offline backup matches pre-update PDF/photo bytes and observation metadata', flush=True)
                caches = page.evaluate("async () => (await caches.keys()).filter(k => k.startsWith('inspector-shell:'))")
                assert len(caches) == 1, f"Old shell cache was not cleaned up: {caches}"
                print(f"PASS 7: Cold offline reopen of Build B ({ver_b}) succeeded; single clean cache", flush=True)
            finally:
                ctx.close()
                if srv is not None:
                    stop_server(srv)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("build_a", type=Path)
    p.add_argument("build_b", type=Path)
    p.add_argument("ver_a")
    p.add_argument("ver_b")
    p.add_argument("--backup", type=Path, help="optional north-bay synthetic .iab regression fixture")
    args = p.parse_args()
    run(args.build_a, args.build_b, args.ver_a, args.ver_b, args.backup)
