"""Check the preview nginx configuration in temporary directories on loopback."""
import http.client
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time

# e.g. python3 test_serve.py /usr/sbin/nginx /etc/nginx/mime.types
nginx, mime = map(lambda x: str(Path(x).resolve(strict=True)), sys.argv[1:])
with tempfile.TemporaryDirectory(prefix="inspector-nginx-") as work:
    d = Path(work)
    run = d / "runtime"
    run.mkdir()
    for version in ["first", "second"]:
        web = d / version / "web"
        web.mkdir(parents=True)
        (web / "index.html").write_text(f"<title>synthetic {version}</title>")
        (web / "sqlite3.wasm").write_bytes(b"synthetic wasm")
        (web / "drift_worker.js").write_text("/* synthetic worker */")
    current = d / "current"
    current.symlink_to(d / "first", target_is_directory=True)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    raw = Path(__file__).with_name("nginx.conf").read_text()
    if raw.count("listen ") != 1 or raw.count("listen 127.0.0.1:18567;") != 1:
        raise SystemExit("Unexpected preview listener configuration")
    text = raw.replace("127.0.0.1:18567", f"127.0.0.1:{port}").replace(
        "/run/inspector-preview", str(run)).replace(
        "/srv/inspector-assistant/current", str(current)).replace(
        "/etc/nginx/mime.types", mime)
    conf = d / "nginx.conf"
    conf.write_text(text)
    cmd = [nginx, "-e", "stderr", "-p", str(run) + "/", "-c", str(conf)]
    subprocess.run(cmd + ["-t"], check=True)
    proc = subprocess.Popen(cmd + ["-g", "daemon off;"])

    def request(path, method="GET"):
        con = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            con.request(method, path)
            r = con.getresponse()
            return r.status, dict(r.getheaders()), r.read()
        finally:
            con.close()

    def check(label, value):
        if not value:
            raise AssertionError(label)
        print("PASS", label)

    try:
        for _ in range(40):
            if proc.poll() is not None:
                raise RuntimeError(f"nginx exited: {proc.returncode}")
            try:
                status, headers, body = request("/")
                break
            except ConnectionRefusedError:
                time.sleep(.05)
        else:
            raise RuntimeError("private nginx did not start")
        check("root serves selected release", status == 200 and b"synthetic first" in body)
        check("isolation headers", headers.get("Cross-Origin-Opener-Policy") == "same-origin"
              and headers.get("Cross-Origin-Embedder-Policy") == "require-corp")
        check("safe release cache and MIME policy", headers.get("Cache-Control") == "no-cache"
              and headers.get("X-Content-Type-Options") == "nosniff")
        s, h, b = request("/sqlite3.wasm")
        check("WASM MIME and exact bytes", s == 200 and h.get("Content-Type") == "application/wasm"
              and b == b"synthetic wasm")
        s, h, b = request("/drift_worker.js")
        check("worker served as JavaScript", s == 200 and h.get("Content-Type") in
              ("application/javascript", "text/javascript"))
        check("missing resource is a real 404", request("/missing.png")[0] == 404)
        check("business API not exposed", request("/api/health")[0] == 404)
        check("write method refused", request("/", "POST")[0] in (403, 405))
        for version in ["second", "first"]:
            next_link = d / "next"
            next_link.symlink_to(d / version, target_is_directory=True)
            os.replace(next_link, current)
            check("atomic switch to " + version, request("/")[2] == f"<title>synthetic {version}</title>".encode())
    finally:
        proc.terminate()
        proc.wait(timeout=5)
