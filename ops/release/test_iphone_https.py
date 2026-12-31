"""Run with INSPECTOR_TEST_NGINX and INSPECTOR_TEST_MIME for an actual synthetic loopback TLS rehearsal."""
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import iphone_pilot as pilot
import test_iphone_pilot as fixture


@unittest.skipUnless(os.getenv("INSPECTOR_TEST_NGINX") and os.getenv("INSPECTOR_TEST_MIME") and shutil.which("openssl"),
                     "needs nginx executable, mime.types and openssl")
class Https(unittest.TestCase):
    def test_gated_https_promote_then_same_origin_update_and_rollback(self):
        nginx = os.environ["INSPECTOR_TEST_NGINX"]
        mime = os.environ["INSPECTOR_TEST_MIME"]
        f = fixture.Pilot()
        f.setUp()
        self.addCleanup(f.doCleanups)
        t = f.tmp
        key, crt = t/"test.key", t/"test.crt"
        subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=localhost",
                        "-addext","subjectAltName=IP:127.0.0.1","-keyout",str(key),"-out",str(crt)],check=True,
                       stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        password = secrets.token_hex(20)
        encoded = subprocess.check_output(["openssl","passwd","-6","-stdin"],input=(password+"\n").encode())
        (t/"users").write_bytes(b"qa:"+encoded)
        netrc=t/"netrc"
        netrc.write_text("machine 127.0.0.1 login qa password "+password+"\n")
        netrc.chmod(0o600)
        with socket.socket() as s:
            s.bind(("127.0.0.1",0))
            port=s.getsockname()[1]
        host=f"https://127.0.0.1:{port}"
        conf=(Path(__file__).resolve().parents[1]/"contabo-preview/iphone-pilot.nginx.conf.example").read_text()
        substitutions={"listen 443 ssl;":f"listen 127.0.0.1:{port} ssl;","PILOT_HOST":"127.0.0.1",
              "CERTIFICATE_CHAIN":str(crt),"PRIVATE_KEY_PATH":str(key),"/srv/inspector-iphone":str(f.base),
              "/etc/nginx/mime.types":mime,"/etc/inspector-iphone/pilot.htpasswd":str(t/"users")}
        for a,b in substitutions.items(): conf=conf.replace(a,b)
        (t/"nginx.conf").write_text(f"worker_processes 1; pid {t}/pid; error_log {t}/error; events {{}} "
                                   f"http {{access_log off; client_body_temp_path {t}/body; "
                                   f"proxy_temp_path {t}/proxy; fastcgi_temp_path {t}/fc; "
                                   f"uwsgi_temp_path {t}/uw; scgi_temp_path {t}/sc; {conf} }}")
        cmd=[nginx,"-e","stderr","-p",str(t),"-c",str(t/"nginx.conf")]
        subprocess.run(cmd+["-t"],check=True)
        proc=subprocess.Popen(cmd+["-g","daemon off;"])
        def close():
            proc.terminate()
            proc.wait(timeout=5)
        self.addCleanup(close)
        with patch.dict(os.environ,{"CURL_CA_BUNDLE":str(crt),"NO_PROXY":"127.0.0.1","no_proxy":"127.0.0.1"}):
            for _ in range(50):
                if proc.poll() is not None: self.fail("Temporary nginx stopped")
                try:
                    with socket.create_connection(("127.0.0.1",port),timeout=.3): break
                except OSError: time.sleep(.05)
            for sha in (f.sha, "2"*40):
                f.bundle(sha)
                with patch.object(pilot,"approved",return_value=sha):
                    pilot.promote(f.inbox,f.base,host,netrc)
                self.assertEqual((f.base/"current/web/SOURCE_COMMIT").read_text(),sha)
                if sha==f.sha: old=pilot.active(f.base)
            pilot.switch(f.base,old)
            pilot.smoke(host,netrc,f.base/"current/web")
            # The app is deliberately a read-only authenticated shell: no writes or private files served.
            for url,method,wanted in [("/", "POST","403"),("/never-copy-this.txt","GET","404"),
                                      ("/.env","GET","404"),("/api/health","GET","404")]:
                status=subprocess.check_output(["curl","-q","-sS","--netrc-file",str(netrc),"-X",method,
                                                "-o","/dev/null","-w","%{http_code}",host+url],text=True)
                self.assertEqual(status,wanted)


if __name__=="__main__": unittest.main()
