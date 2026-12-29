#!/usr/bin/env python3
"""End-to-end two-build (A -> B) sealed Flutter web update test using Playwright.

Tests:
1. Build A installs its sealed offline shell and reports 'Offline ready'.
2. Publish Build B, interrupt B's download at the HTTP server -> B is discarded,
   Build A stays active with zero waiting worker.
3. Go offline (stop server) -> reopen Build A offline -> still Build A!
4. Restart server with Build B and open tab 2 (marked busy) -> Build B stages as
   waiting without auto-switching; busy tab blocks applyUpdate.
5. Clear busy flag & close tab 2 -> applyUpdate activates Build B safely.
6. Stop server -> cold reopen Build B offline -> single clean cache!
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


def run(build_a: Path, build_b: Path, ver_a: str, ver_b: str):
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
            )
            try:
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
                )
                page = ctx.pages[0]
                page.goto(url, wait_until="load")
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_a}'",
                    timeout=30000,
                )
                print(f"PASS 3: Cold offline reopen of Build A ({ver_a}) succeeded (server stopped)", flush=True)

                # Restart server with Build B -> open tab 2 marked busy
                srv = start_server(live, fault, port)
                page2 = ctx.new_page()
                page2.goto(url, wait_until="load")
                page2.wait_for_function("() => Boolean(window.__inspectorShell)", timeout=30000)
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

                # Broadcast busy heartbeat from tab 2 and attempt applyUpdate from tab 1 -> blocked!
                page2.evaluate("""() => {
                  const ch = new BroadcastChannel('inspector-assistant-tabs');
                  ch.postMessage({type:'state', tabId:'tab2-test', busy:true});
                }""")
                time.sleep(0.3)
                page.evaluate("() => window.__inspectorShell.applyUpdate()")
                time.sleep(1.5)
                st_blocked = page.evaluate("() => window.__inspectorShell.getState()")
                assert st_blocked["appVersion"] == ver_a, f"Busy tab must block forced reload: {st_blocked}"
                print("PASS 5: Busy peer tab blocked premature reload", flush=True)

                # Release busy flag on tab 2, close tab 2, and applyUpdate from tab 1
                page2.evaluate("""() => {
                  const ch = new BroadcastChannel('inspector-assistant-tabs');
                  ch.postMessage({type:'bye', tabId:'tab2-test'});
                }""")
                page2.close()
                time.sleep(0.5)
                page.evaluate("() => window.__inspectorShell.applyUpdate()")
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_b}'",
                    timeout=45000,
                )
                print(f"PASS 6: Activated Build B ({ver_b}) safely", flush=True)

                # Stop server -> verify Build B cold-reopens offline with single cache
                stop_server(srv)
                srv = None
                ctx.close()
                ctx = p.chromium.launch_persistent_context(
                    str(profile),
                    headless=True,
                    executable_path=chromium,
                    viewport={"width": 1280, "height": 840},
                )
                page = ctx.pages[0]
                page.goto(url, wait_until="load")
                page.wait_for_function(
                    f"() => window.__inspectorShell && window.__inspectorShell.getState().appVersion === '{ver_b}'",
                    timeout=30000,
                )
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
    args = p.parse_args()
    run(args.build_a, args.build_b, args.ver_a, args.ver_b)
