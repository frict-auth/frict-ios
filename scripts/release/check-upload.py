"""Exits 1 unless altool's JSON output (the file given) reports no errors.

Xcode 26's altool can exit 0 after a failed upload, so its output is the evidence.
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


def main(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    print(text)
    try:
        output = json.loads(text)
    except json.JSONDecodeError as e:
        print(f"::error::altool output is not JSON ({e}); treating the upload as failed")
        return 1
    found = list(errors(output))
    for where, value in found:
        print(f"::error::altool reported {where}: {json.dumps(value)}")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
