#!/usr/bin/env python3
"""Disposable HTTP integration tests. Needs .NET 10, OpenSSL and PostgreSQL 17 tools; never uses an existing DB."""
import base64
import concurrent.futures
import contextlib
import http.server
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess as sp
import tempfile
import threading
import time
import urllib.error
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "server/Inspector.Api/bin/Release/net10.0/Inspector.Api.dll"
PG = os.environ.get("PG_BIN", "")
DOTNET = os.environ.get("DOTNET_EXE", "dotnet")
A, B, ADMIN, ENG, OTHER, PREVIOUS, P1, P2 = [str(uuid.uuid4()) for _ in range(8)]


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def run(*args, data=None, env=None):
    p = sp.run(args, input=data, capture_output=True, env=env, timeout=60)
    if p.returncode:
        raise RuntimeError(f"{Path(str(args[0])).name} failed: {p.stderr.decode()[-900:]}")
    return p.stdout


def pg(name):
    return str(Path(PG) / name) if PG else name


def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def eventually(check, seconds=20):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        try:
            if check():
                return
        except (OSError, RuntimeError):
            pass
        time.sleep(.12)
    raise AssertionError("Service did not become ready within the test budget.")


def stop(p):
    if p.poll() is None:
        p.terminate()
        try:
            p.wait(8)
        except sp.TimeoutExpired:
            p.kill()
            p.wait(5)


def start_app(tmp, dsn, cfg):
    url = "http://127.0.0.1:" + str(port())
    env = dict(os.environ)
    # Never inherit a developer's identity provider or database setting.
    for key in list(env):
        if key.lower().startswith(("workspaceauth", "connectionstrings", "aspnetcore_", "dotnet_startup")):
            env.pop(key)
    env.update({
        "ASPNETCORE_ENVIRONMENT": "Production", "ASPNETCORE_URLS": url,
        "ConnectionStrings__Inspector": dsn, "SSL_CERT_FILE": str(tmp / "ca.crt"),
        "DOTNET_EnableDiagnostics": "0", "DOTNET_NOLOGO": "1",
        "NO_PROXY": "127.0.0.1,localhost", "no_proxy": "127.0.0.1,localhost", **cfg})
    with (tmp / "app.log").open("ab") as log:
        proc = sp.Popen([DOTNET, str(APP)], cwd=tmp, env=env, stdout=log, stderr=sp.STDOUT)
    return proc, url


def request(url, path, token=None, body=None):
    data = json.dumps(body).encode() if body is not None else None
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url + path, method="GET" if data is None else "PUT", headers=headers, data=data)
    try:
        response = urllib.request.urlopen(req, timeout=10)
    except urllib.error.HTTPError as e:
        response = e
    with response:
        raw = response.read()
        return response.status, json.loads(raw) if raw and "json" in response.headers.get("content-type", "") else None, response.headers


def main():
    if not __debug__:
        raise SystemExit('Run tests without Python assertion optimization.')
    if not APP.is_file():
        raise SystemExit("Build server/Inspector.Api in Release first.")
    if hasattr(os, "geteuid") and os.geteuid() == 0:
        raise SystemExit("Use an unprivileged user for this disposable PostgreSQL cluster.")
    with tempfile.TemporaryDirectory(prefix="ins-workspace-") as directory, contextlib.ExitStack() as stack:
        tmp = Path(directory)
        owner_secret, app_secret = secrets.token_hex(24), secrets.token_hex(24)
        password_file = tmp / "owner.password"
        password_file.write_text(owner_secret + "\n"); password_file.chmod(0o600)
        def psql(command, name="fixture_owner"):
            return run(pg("psql"), "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-p", str(pgport),
                       "-U", name, "-d", "postgres", data=command.encode(), env={**os.environ,"PGPASSWORD":owner_secret if name=="fixture_owner" else app_secret}).decode().strip()
        pgport = port()
        run(pg("initdb"), "-D", str(tmp/"cluster"), "--auth-local=reject", "--auth-host=scram-sha-256", "--pwfile", str(password_file),
            "--encoding=UTF8", "--locale=C", "-U", "fixture_owner", "--no-sync")
        with (tmp/"pg.log").open("wb") as log:
            proc = sp.Popen([pg("postgres"), "-D", str(tmp/"cluster"), "-k", "",
                             "-p", str(pgport), "-h", "127.0.0.1", "-c", "shared_buffers=16MB",
                             "-c", "max_connections=24", "-c", "unix_socket_permissions=0700"],
                            stdout=log, stderr=sp.STDOUT)
        stack.callback(stop, proc)
        eventually(lambda: psql("SELECT 1;") == "1")
        psql((ROOT/"database/001_initial.sql").read_text())
        psql((ROOT/"tests/constraints.sql").read_text())
        psql((ROOT/"database/002_workspace_identities.sql").read_text())
        psql(f"""
            CREATE ROLE inspector_runtime LOGIN PASSWORD '{app_secret}' NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOBYPASSRLS;
            GRANT USAGE ON SCHEMA public TO inspector_runtime;
            GRANT SELECT ON public.members, public.workspace_identities TO inspector_runtime;
            GRANT SELECT, INSERT ON public.projects TO inspector_runtime;
            """)
        print("PASS: pristine PG17, base constraints, additive identity migration and restricted grants")
        def dsn(user):
            password = owner_secret if user == "fixture_owner" else app_secret
            return f"Host=127.0.0.1;Port={pgport};Database=postgres;Username={user};Password={password};Maximum Pool Size=8;Timeout=3"

        # A fresh local authority only for this test. The real API still downloads discovery/JWKS over HTTPS.
        run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Inspector test CA",
            "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign,cRLSign",
            "-keyout", str(tmp/"ca.key"), "-out", str(tmp/"ca.crt"))
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=localhost",
            "-keyout", str(tmp/"tls.key"), "-out", str(tmp/"tls.csr"))
        (tmp/"ext").write_text("subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth\n")
        run("openssl", "x509", "-req", "-days", "1", "-in", str(tmp/"tls.csr"), "-CA", str(tmp/"ca.crt"),
            "-CAkey", str(tmp/"ca.key"), "-CAcreateserial", "-extfile", str(tmp/"ext"), "-out", str(tmp/"tls.crt"))
        run("openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", str(tmp/"jwt.key"))
        mod_hex = run("openssl", "rsa", "-in", str(tmp/"jwt.key"), "-noout", "-modulus").decode().strip().split("=")[1]
        pub = {"kty":"RSA", "kid":"workspace-fixture", "use":"sig", "alg":"RS256", "e":"AQAB", "n":b64(bytes.fromhex(mod_hex))}
        class Authority(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                docs = {"/.well-known/openid-configuration":{"issuer":issuer, "jwks_uri":issuer + "/keys"},
                        "/keys":{"keys":[pub]}}
                if self.path not in docs:
                    self.send_error(404)
                    return
                data = json.dumps(docs[self.path]).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data)))
                self.end_headers(); self.wfile.write(data)
            def log_message(self, *_): pass
        oidc = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Authority)
        issuer = f"https://127.0.0.1:{oidc.server_port}"
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(str(tmp/"tls.crt"), str(tmp/"tls.key"))
        oidc.socket = tls.wrap_socket(oidc.socket, server_side=True)
        threading.Thread(target=oidc.serve_forever, daemon=True).start()
        stack.callback(oidc.server_close); stack.callback(oidc.shutdown)
        cfg = {"WorkspaceAuth__Enabled":"true","WorkspaceAuth__Issuer":issuer,"WorkspaceAuth__Audience":"inspector-api"}
        def token(sub, **overrides):
            now = int(time.time())
            payload = dict(iss=issuer, aud="inspector-api", sub=sub, scope="inspector.projects", iat=now-5, nbf=now-5, exp=now+300)
            payload.update(overrides)
            raw = (b64(json.dumps({"alg":"RS256","kid":pub["kid"],"typ":"at+jwt"}).encode()) + "." +
                   b64(json.dumps(payload).encode())).encode()
            return raw.decode() + "." + b64(run("openssl","dgst","-sha256","-sign",str(tmp/"jwt.key"),data=raw))
        psql(f"""
          INSERT INTO companies VALUES ('{A}','Alpha'),('{B}','Bravo');
          INSERT INTO members VALUES ('{A}','{ADMIN}','admin'),('{A}','{ENG}','engineer'),('{B}','{OTHER}','admin'),('{A}','{PREVIOUS}','engineer');
          INSERT INTO workspace_identities VALUES ('{issuer}','admin-opaque','{ADMIN}'),
            ('{issuer}','engineer-opaque','{ENG}'),('{issuer}','other-opaque','{OTHER}'),
            ('https://previous-issuer.invalid','previous-member','{PREVIOUS}');
        """)
        api = f"/api/companies/{A}/projects"
        proc, url = start_app(tmp, dsn("fixture_owner"), {})
        stack.callback(stop, proc)
        eventually(lambda: request(url, "/health/ready")[0] == 200)
        assert request(url, api)[0] == 404
        stop(proc)
        proc, url = start_app(tmp, dsn("fixture_owner"), cfg)
        stack.callback(stop, proc)
        assert proc.wait(12) != 0
        assert "dedicated restricted database role" in (tmp/"app.log").read_text()
        psql("GRANT SELECT (file_key) ON public.photos TO inspector_runtime;")
        proc, url = start_app(tmp, dsn("inspector_runtime"), cfg)
        stack.callback(stop, proc)
        assert proc.wait(12) != 0
        psql("REVOKE SELECT (file_key) ON public.photos FROM inspector_runtime;")
        print("PASS: default-off business routes; opt-in rejects owner and overprivileged column grants")
        proc, url = start_app(tmp, dsn("inspector_runtime"), cfg)
        stack.callback(stop, proc)
        eventually(lambda: request(url, "/health/ready")[0] == 200)
        t = token("admin-opaque"); engineer = token("engineer-opaque", roles=["admin"])
        other = token("other-opaque")
        def expect(expected, path=api, who=None, body=None):
            actual, data, headers = request(url, path, who, body)
            assert actual == expected, (expected, actual, path, data)
            assert "no-store" in headers.get("Cache-Control","")
            return data
        expect(401)
        expect(401, who=token("admin-opaque", aud="other-api"))
        expect(401, who=token("admin-opaque", iss="https://unrelated.invalid"))
        expect(401, who=token("admin-opaque", exp=int(time.time())-120, nbf=int(time.time())-200))
        expect(403, who=token("admin-opaque", scope="another.scope"))
        expect(404, who=token("previous-member"))
        expect(404, who=token("not-provisioned")); expect(404, who=other)
        assert expect(200, who=engineer) == {"items":[], "nextAfter":None}
        print("PASS: signed OIDC discovery, fresh identity, bad audience/issuer/expiry, missing scope or membership, empty member list")
        url1=api+"/"+P1; url2=api+"/"+P2
        body={"name":"  برج • A  ", "timeZone":"Africa/Cairo"}
        expect(403, url1, engineer, body); expect(404, url1, other, body)
        expect(400, url1, t, {"name":"A","timeZone":"not/a/zone"})
        expect(400, url1, t, {"name":" ","timeZone":"UTC"})
        assert psql("SELECT count(*) FROM projects;") == "0"
        expected={"id":P1, "name":"برج • A", "timeZone":"Africa/Cairo"}
        assert expect(201, url1, t, body) == expected
        assert expect(200, url1, t, body) == expected
        expect(409, url1, t, {"name":"Changed","timeZone":"Africa/Cairo"})
        assert expect(200, who=engineer)["items"] == [expected]
        assert expect(200, f"/api/companies/{B}/projects", other)["items"] == []
        print("PASS: owner/engineer/company boundaries, validation, Unicode, replay and conflict")
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as threads:
            replies = list(threads.map(lambda _: request(url, url2, t, {"name":"East","timeZone":"UTC"})[0], range(6)))
        assert sorted(replies) == [200]*5+[201], replies
        assert psql(f"SELECT count(*) FROM projects WHERE company_id='{A}';") == "2"
        first = expect(200, api+"?limit=1", t)
        assert len(first["items"]) == 1 and first["nextAfter"] == first["items"][0]["id"]
        last = expect(200, api+"?limit=1&after="+first["nextAfter"], t)
        assert len(last["items"]) == 1 and last["nextAfter"] is None
        assert {first["items"][0]["id"], last["items"][0]["id"]} == {P1,P2}
        expect(400, api+"?limit=101", t)
        print("PASS: six simultaneous exact requests commit one row; stable tenant pagination")
        psql(f"UPDATE members SET role='engineer' WHERE company_id='{A}' AND user_id='{ADMIN}';")
        expect(403,url1,t,body)
        psql(f"DELETE FROM members WHERE company_id='{A}' AND user_id='{ADMIN}';")
        expect(404,who=t)
        assert psql("SELECT count(*) FROM projects;") == "2"
        print("PASS: same still-valid JWT immediately loses write and read after committed membership changes")
        from field_visits import run_field_checks
        stop(proc)
        run_field_checks(tmp=tmp, stack=stack, cfg=cfg, psql=psql, dsn=dsn, start_app=start_app,
                         stop=stop, request=request, eventually=eventually, token=token, company=A,
                         other_company=B, admin=ADMIN, eng=ENG, project=P1, second_project=P2)
        print("Workspace project and field integration: PASS (synthetic records; no real accounts).")


if __name__ == "__main__":
    main()
