"""Validate a staged input set before building or timing."""

import hashlib
import json
from pathlib import Path


NODE_VERSION = json.loads(
    (Path(__file__).resolve().parent / "compare/protocol/ENVIRONMENT.json").read_bytes()
)["node"]


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def verify(base):
    data = json.loads((base / "inputs.json").read_text())
    for name, value in data["files"].items():
        if digest(base / name) != value:
            raise ValueError("Changed input file: " + name)
    return data


if __name__ == "__main__":
    inputs = verify(Path(__file__).resolve().parent)
    print("Verified inputs for", inputs["release"], inputs["commit"])
