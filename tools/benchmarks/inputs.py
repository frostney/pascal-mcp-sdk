"""Validate a staged input set before building or timing."""

import hashlib
import json
from pathlib import Path


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def verify(base):
    data = json.loads((base / "inputs.json").read_text())
    for name, value in data["files"].items():
        if digest(base / name) != value:
            raise ValueError("Changed input file: " + name)
    return data


if __name__ == "__main__":
    print("Verified inputs for", verify(Path(__file__).resolve().parent)["release"])
