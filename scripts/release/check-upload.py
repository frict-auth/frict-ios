"""Exits 1 unless altool's output reports no error.

Usage: check-upload.py STDOUT_FILE STDERR_FILE. stdout must be JSON with no non-empty *error*
key, and stderr must have no "ERROR:" line: Xcode 26's altool can exit 0 after a failed upload.
"""

import json
import sys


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


def main(stdout_path, stderr_path):
    with open(stdout_path, encoding="utf-8") as f:
        stdout = f.read()
    with open(stderr_path, encoding="utf-8") as f:
        stderr = f.read()
    print("altool stdout:", stdout, sep="\n")
    print("altool stderr:", stderr, sep="\n")
    failed = False
    for line in stderr.splitlines():
        if "ERROR:" in line:
            print(f"::error::altool: {line.strip()}")
            failed = True
    try:
        output = json.loads(stdout)
    except json.JSONDecodeError as e:
        print(f"::error::altool stdout is not JSON ({e}); treating the upload as failed")
        return 1
    for where, value in errors(output):
        print(f"::error::altool reported {where}: {json.dumps(value)}")
        failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
