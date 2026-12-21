import hashlib
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
checks = [(manifest["catalog"]["file"], manifest["catalog"]["bytes"], manifest["catalog"]["sha256"])]
for case in manifest["video"].values():
    checks.append((case["movie_file"], case["movie_bytes"], case["movie_sha256"]))
    if case["sidecar_file"] is not None:
        checks.append((case["sidecar_file"], case["sidecar_bytes"], case["sidecar_sha256"]))
for img in manifest["snapshot"].values():
    checks.append((img["file"], img["bytes"], img["sha256"]))
for rel, expected_bytes, expected_sha in checks:
    data = (root / rel).read_bytes()
    if len(data) != expected_bytes:
        raise SystemExit(
            f"Fixture byte-size mismatch for {rel}: expected {expected_bytes}, got {len(data)}"
        )
    actual_sha = hashlib.sha256(data).hexdigest()
    if actual_sha != expected_sha:
        raise SystemExit(
            f"Fixture SHA-256 mismatch for {rel}: expected {expected_sha}, got {actual_sha}"
        )
print(f"Verified {len(checks)} fixtures against manifest.json (size and SHA-256)")
