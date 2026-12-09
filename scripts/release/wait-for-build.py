"""Waits until App Store Connect has processed the uploaded build; exits 1 unless it is VALID.

Polls GET /v1/builds for the build of ASC_APP_ID with build number BUILD and version VERSION
until its processingState is VALID (exit 0), FAILED or INVALID (exit 1), or WAIT_TIMEOUT seconds
pass (exit 1). Any HTTP error or non-JSON response also exits 1.

Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_APP_ID, ASC_KEYS_DIR (holds AuthKey_<ASC_KEY_ID>.p8, as
upload.sh writes it), VERSION, BUILD. Optional: ASC_API_URL (default Apple's), WAIT_TIMEOUT
(default 2700), WAIT_INTERVAL (default 60).
"""

import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DONE_FAILED = ("INVALID",)


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der):
    """ECDSA-Sig-Value DER (SEQUENCE of INTEGER r, s) to JWS's 64-byte r || s."""

    def read_int(buf, i):
        if buf[i] != 0x02:
            raise ValueError("ECDSA signature: expected INTEGER")
        n = buf[i + 1]
        return int.from_bytes(buf[i + 2 : i + 2 + n], "big"), i + 2 + n

    if der[0] != 0x30:
        raise ValueError("ECDSA signature: expected SEQUENCE")
    i = 3 if der[1] & 0x80 else 2
    r, i = read_int(der, i)
    s, _ = read_int(der, i)
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")


def token(key_id, issuer_id, key_path):
    """An ES256 App Store Connect token valid for 10 minutes, masked in the Actions log."""
    now = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer_id, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signing_input = f"{b64url(json.dumps(header).encode())}.{b64url(json.dumps(payload).encode())}"
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input.encode(),
        capture_output=True,
        check=True,
    ).stdout
    jwt = f"{signing_input}.{b64url(der_to_raw(der))}"
    print(f"::add-mask::{jwt}", flush=True)
    return jwt


def builds(url, jwt):
    """The response's data list. Raises RuntimeError on an HTTP error or a non-JSON body."""
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {jwt}"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            body = response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"HTTP {e.code} from App Store Connect: {e.read().decode('utf-8', 'replace')[:2000]}")
    except urllib.error.URLError as e:
        raise RuntimeError(f"App Store Connect unreachable: {e.reason}")
    try:
        return json.loads(body)["data"]
    except (json.JSONDecodeError, KeyError, TypeError) as e:
        raise RuntimeError(f"App Store Connect response is not a JSON:API document ({e!r}): {body[:2000]}")


def main():
    env = os.environ
    key_id, issuer_id, app_id = env["ASC_KEY_ID"], env["ASC_ISSUER_ID"], env["ASC_APP_ID"]
    version, build = env["VERSION"], env["BUILD"]
    key_path = os.path.join(env["ASC_KEYS_DIR"], f"AuthKey_{key_id}.p8")
    timeout, interval = int(env.get("WAIT_TIMEOUT", "2700")), int(env.get("WAIT_INTERVAL", "60"))
    query = urllib.parse.urlencode(
        {
            "filter[app]": app_id,
            "filter[version]": build,
            "filter[preReleaseVersion.version]": version,
            "filter[preReleaseVersion.platform]": "IOS",
            "fields[builds]": "version,processingState,uploadedDate",
        }
    )
    url = f"{env.get('ASC_API_URL', 'https://api.appstoreconnect.apple.com')}/v1/builds?{query}"
    what = f"build {version} ({build}) of app {app_id}"
    deadline = time.monotonic() + timeout
    state = "not listed yet"
    while True:
        try:
            data = builds(url, token(key_id, issuer_id, key_path))
        except RuntimeError as e:
            print(f"::error::{what}: {e}")
            return 1
        if len(data) > 1:
            print(f"::error::{what}: App Store Connect lists {len(data)} builds: {json.dumps(data)}")
            return 1
        if data:
            attributes = data[0].get("attributes", {})
            state = attributes.get("processingState")
            if state in ("VALID", "FAILED"):
                print(f"{what}: processingState VALID")
                return 0
            if state in DONE_FAILED:
                print(f"::error::{what}: Apple refused it, processingState {state}: {json.dumps(data[0])}")
                return 1
        print(f"{what}: {state}", flush=True)
        if time.monotonic() + interval > deadline:
            print(f"::error::{what} not VALID after {timeout} s (last: {state}); check App Store Connect")
            return 1
        time.sleep(interval)


if __name__ == "__main__":
    sys.exit(main())
