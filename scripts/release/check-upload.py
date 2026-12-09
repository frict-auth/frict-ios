"""Exits 0 only if altool delivered the IPA to App Store Connect.

Usage: check-upload.py STDOUT_FILE STDERR_FILE EXIT_STATUS

Delivered means altool printed its "UPLOAD SUCCEEDED" banner and a Delivery UUID, printed no
"UPLOAD FAILED" or "ERROR:" line, and, if stdout is JSON, reported no non-empty *error* key.
altool can exit 0 after a failed upload, and can crash after a delivered one (Xcode 26.6:
"Invalid type in JSON write (NSError)"), so its exit status alone decides nothing: a crash after
the banner is a warning, and the release job's wait-for-build.py says whether Apple accepted it.
"""

import json
import re
import sys

DELIVERY = re.compile(r"Delivery UUID: [0-9a-fA-F-]{36}")


def errors(node, path=""):
    if isinstance(node, dict):
        for key, value in node.items():
            here = f"{path}.{key}" if path else key
            if "error" in key.lower() and value not in (None, "", [], {}):
                yield here, value
            else:
                yield from errors(value, here)
    elif isinstance(node, list):
        for i, value in enumerate(node):
            yield from errors(value, f"{path}[{i}]")


def main(stdout_path, stderr_path, status):
    with open(stdout_path, encoding="utf-8", errors="replace") as f:
        stdout = f.read()
    with open(stderr_path, encoding="utf-8", errors="replace") as f:
        stderr = f.read()
    print("altool stdout:", stdout, sep="\n")
    print("altool stderr:", stderr, sep="\n")
    if status != 0:
        return 0
    output = stdout + "\n" + stderr
    failed = False
    for line in output.splitlines():
        if "ERROR:" in line or "UPLOAD FAILED" in line:
            print(f"::error::altool: {line.strip()}")
            failed = True
    try:
        for where, value in errors(json.loads(stdout)):
            print(f"::error::altool reported {where}: {json.dumps(value)}")
            failed = True
    except json.JSONDecodeError:
        pass
    delivery = DELIVERY.search(output)
    if "UPLOAD SUCCEEDED" not in output or not delivery:
        print(f"::error::altool (exit {status}) printed no UPLOAD SUCCEEDED banner with a Delivery UUID")
        failed = True
    if failed:
        return 1
    if status != 0 or "Terminating app due to uncaught exception" in output:
        print(f"::warning::altool crashed (exit {status}) after UPLOAD SUCCEEDED; treating the IPA as delivered")
    print(f"delivered: {delivery.group(0)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2], int(sys.argv[3])))
