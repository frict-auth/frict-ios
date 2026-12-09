"""A stand-in App Store Connect API for test-gates.sh: runs COMMAND with ASC_API_URL pointing at it.

Usage: fake-asc.py MODE PUBLIC_KEY_PEM -- COMMAND...; exits with COMMAND's status.
Every request must carry an ES256 token that PUBLIC_KEY_PEM verifies, with the kid, iss and aud
Apple requires and a lifetime of at most 20 minutes, and must ask for the build of ASC_APP_ID,
BUILD and VERSION; otherwise the answer is HTTP 401 or 400. MODE picks the answers:
  valid    PROCESSING, then VALID       failed   PROCESSING, then FAILED with Apple's state
  absent   no build, ever               html     an HTML page with status 200
  error    HTTP 500
"""

import base64
import json
import os
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def unb64url(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def raw_to_der(raw):
    def integer(b):
        b = b.lstrip(b"\0") or b"\0"
        if b[0] & 0x80:
            b = b"\0" + b
        return bytes([0x02, len(b)]) + b

    body = integer(raw[:32]) + integer(raw[32:])
    return bytes([0x30, len(body)]) + body


def token_problem(authorization, public_key):
    """Why the Authorization header is not a token Apple would accept, or None."""
    if not authorization.startswith("Bearer "):
        return "no bearer token"
    try:
        header_b64, payload_b64, sig_b64 = authorization[len("Bearer ") :].split(".")
        header, payload = json.loads(unb64url(header_b64)), json.loads(unb64url(payload_b64))
        raw = unb64url(sig_b64)
    except ValueError as e:
        return f"malformed token: {e}"
    env = os.environ
    want = {"alg": "ES256", "kid": env["ASC_KEY_ID"], "typ": "JWT"}
    if header != want:
        return f"header {header}, want {want}"
    if payload.get("iss") != env["ASC_ISSUER_ID"] or payload.get("aud") != "appstoreconnect-v1":
        return f"payload {payload}"
    if not 0 < payload["exp"] - payload["iat"] <= 1200:
        return f"lifetime {payload['exp'] - payload['iat']} s"
    if len(raw) != 64:
        return f"signature is {len(raw)} bytes, not JWS's 64-byte r || s"
    with tempfile.NamedTemporaryFile() as sig:
        sig.write(raw_to_der(raw))
        sig.flush()
        verified = subprocess.run(
            ["openssl", "dgst", "-sha256", "-verify", public_key, "-signature", sig.name],
            input=f"{header_b64}.{payload_b64}".encode(),
            capture_output=True,
        )
    return None if verified.returncode == 0 else "signature does not verify"


def handler(mode, public_key):
    requests = {"n": 0}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def send(self, status, body, content_type="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.end_headers()
            self.wfile.write(body.encode())

        def do_GET(self):
            url = urllib.parse.urlsplit(self.path)
            query = dict(urllib.parse.parse_qsl(url.query))
            env = os.environ
            want = {
                "filter[app]": env["ASC_APP_ID"],
                "filter[version]": env["BUILD"],
                "filter[preReleaseVersion.version]": env["VERSION"],
            }
            problem = token_problem(self.headers.get("Authorization", ""), public_key)
            if problem:
                return self.send(401, json.dumps({"errors": [{"status": "401", "detail": problem}]}))
            if url.path != "/v1/builds" or any(query.get(k) != v for k, v in want.items()):
                return self.send(400, json.dumps({"errors": [{"status": "400", "detail": self.path}]}))
            requests["n"] += 1
            if mode == "html":
                return self.send(200, "<html>Service Unavailable</html>", "text/html")
            if mode == "error":
                return self.send(500, json.dumps({"errors": [{"status": "500", "code": "UNEXPECTED_ERROR"}]}))
            if mode == "absent":
                return self.send(200, json.dumps({"data": []}))
            state = "PROCESSING" if requests["n"] == 1 else {"valid": "VALID", "failed": "FAILED"}[mode]
            build = {"type": "builds", "id": "b1", "attributes": {"version": env["BUILD"], "processingState": state}}
            self.send(200, json.dumps({"data": [build]}))

    return Handler


def main(mode, public_key, command):
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler(mode, public_key))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = dict(os.environ, ASC_API_URL=f"http://127.0.0.1:{server.server_address[1]}")
    try:
        return subprocess.run(command, env=env).returncode
    finally:
        server.shutdown()


if __name__ == "__main__":
    if len(sys.argv) < 5 or sys.argv[3] != "--":
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[4:]))
