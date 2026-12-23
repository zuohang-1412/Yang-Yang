"""Independent verifier for virtual Dart test vectors, read only from a private pipe."""

import json
import sys

from verify_backup import Missing, verify


def main():
    fixture = json.load(sys.stdin)
    info = fixture["info"]

    def fetch(path, body=None):
        if path == "/v1/me":
            return {"yangyangId": "simulated"}
        if path == "/v1/devices":
            return {"here": {"sessionId": "independent", "trusted": True}}
        if body is None:
            return {"entries": [info]}
        return {"ready": True, "data": fixture["blocks"][body["part"]]}

    try:
        result = verify(fetch, info["archive"], lambda: fixture["key"], fixture["reference"])
    except Missing:
        return 3
    return 0 if result["manifestVersion"] == 1 else 2


if __name__ == "__main__":
    sys.exit(main())
