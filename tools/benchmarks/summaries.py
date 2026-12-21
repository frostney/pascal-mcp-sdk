#!/usr/bin/env python3
"""Verify results from one or both hosts and write new, versioned CSVs."""

import argparse
import csv
import gzip
import json
import os
import re
import tempfile
from pathlib import Path

import export as standard
from inputs import NODE_VERSION, digest, verify
from stream.results import require, schedule, summarize, validate

HERE = Path(__file__).resolve().parent
PLATFORMS = {"macos": ("Darwin", "arm64"), "linux": ("Linux", "x86_64")}


def load(path):
    return json.loads(path.read_bytes())


def inspect(root, platform):
    meta = load(root / "inputs.json")
    build = load(root / "build.json")
    require(
        re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[a-zA-Z0-9.-]+)?", meta["release"]),
        "Invalid release",
    )
    require(re.fullmatch(r"[0-9a-f]{40}", meta["commit"]), "Invalid source commit")
    require((build["host"], build["arch"]) == PLATFORMS[platform], "Mismatched OS or architecture")
    require(
        build["node"] == NODE_VERSION and build["inputs"] == digest(root / "inputs.json"),
        "Mismatched build",
    )
    for f in (
        "stream/results.py",
        "stream/matrix.py",
        "export.py",
        "compare/commands/plan.py",
        "compare/commands/run_matrix.py",
    ):
        require(meta["files"][f] == digest(HERE / f), f"Use the original analysis code for {f}")
    return meta, build


def streams(root, platform, build, smoke):
    mode = "smoke" if smoke else "full"
    folder = root / ("stream-" + mode)
    plan = schedule(mode)
    require(
        load(folder / "plan.json") == {"mode": mode, "plan": list(map(list, plan)), "build": build},
        "Different schedule or build",
    )
    manifest = load(folder / "complete.json")
    specs = schedule("verify") + plan
    expected = {"-".join(map(str, spec)) + ".json.gz": spec for spec in specs}
    require(not list(folder.glob("*.failed")), "A streaming trial failed")
    require(
        expected.keys() == manifest.keys() == {f.name for f in folder.glob("*.gz")},
        "Incomplete streaming set",
    )
    for name, spec in expected.items():
        src = folder / name
        require(digest(src) == manifest[name], f"Changed streaming trace {name}")
        with gzip.open(src, "rt") as f:
            raw = json.load(f)
        require(raw["plan"] == list(spec), f"Mismatched streaming cell {name}")
        if spec[1] == "verify":
            validate(spec, raw["data"], False)
        else:
            yield summarize(platform, spec, raw["data"], smoke)


def check_verification(raw):
    """Require the actual per-server checks as well as the aggregate contract."""
    contracts = load(raw / "contracts.json")
    targets = contracts["targets"]
    require(targets.keys() == standard.labels.keys(), "Incomplete set of verified servers")
    for name, by_transport in targets.items():
        report = load(raw / f"verify_{name}.json")
        checks = report["checks"]
        require(
            report["mode"] == "verify"
            and report["failed"] == 0
            and len({c["name"] for c in checks}) == len(checks) == report["passed"] == 74
            and all(c["pass"] is True for c in checks),
            f"Failed driver verification for {name}",
        )
        rows = report["observations"]
        require(len(rows) == 102, f"Incomplete exchanges for {name}")
        for transport in ("stdio", "http"):
            ids = [row["id"] for row in rows if row["transport"] == transport]
            count = by_transport[transport]["requests"]
            require(
                count == len(ids) and ids == list(range(1, len(ids) + 1)),
                f"Incomplete {transport} checks for {name}",
            )


def ordinary(root, platform, build, smoke):
    path = root / ("smoke" if smoke else "standard")
    check_verification(path / "raw")
    plan = load(path / "raw/plan.json")
    files = load(root / "inputs.json")["files"]
    copied = {
        "servers/go/cmd/stream/main.go": "stream.go",
        "servers/rust/src/bin/stream.rs": "stream.rs",
        "servers/python/stream.py": "stream.py",
        "servers/typescript/stream.mjs": "stream.mjs",
    }
    bins = {"bin/" + name: sha for name, sha in build["binaries"].items() if name.startswith("bench_")}
    found = {k: v for k, v in plan["inputs"].items() if k.startswith("bin/")}
    require(found == bins, "Unexpected standard binaries")
    for k, value in plan["inputs"].items():
        if k not in bins:
            name = "stream/servers/" + copied[k] if k in copied else "compare/" + k
            require(files[name] == value, "Mismatched source " + k)
    try:
        yield from standard.read(path, platform, smoke)
    except AssertionError as error:
        raise ValueError(
            f"Invalid results in {path / 'raw'}. Check the schedule, verification files and timing samples."
        ) from error


def write(output, rows):
    with output.open("x", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    print(output.name, len(rows), "rows", digest(output))


def combine(mac, linux, suite, dest, stage=None):
    smoke = suite == "smoke"
    require(not dest.exists(), "Choose a new output directory")
    roots = {"macos": mac, "linux": linux}
    records = {name: inspect(path, name) for name, path in roots.items() if path}
    require(records, "Specify --mac or --linux")
    require(len({b["inputs"] for m, b in records.values()}) == 1, "Different SDK or harness inputs")
    meta = next(iter(records.values()))[0]
    version = meta["release"] + ("-smoke" if smoke else "")
    if not smoke and len(records) == 1:
        version += "-" + next(iter(records))
    print("SDK", meta["release"], meta["commit"])
    if stage is not None or suite in ("standard", "all"):
        stage = stage or (mac or linux).parent
        require(
            (stage / "inputs.json").is_file() and verify(stage) == meta,
            "Choose a matching built directory with --stage",
        )
        standard.src = stage / "compare"
    std, stream = [], []
    for platform, (_, build) in records.items():
        path = roots[platform]
        if suite != "stream":
            std.extend(ordinary(path, platform, build, smoke))
        if suite != "standard":
            stream.extend(streams(path, platform, build, smoke))
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        out = Path(tmp) / "export"
        out.mkdir(mode=0o700)
        if std:
            write(out / (version + ".csv"), std)
        if stream:
            write(out / (version + "-streaming.csv"), stream)
        if dest.exists():
            raise FileExistsError(dest)
        out.rename(dest)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Keep Python assertions enabled when checking benchmark results.")
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac", type=Path, help="macOS results directory")
    parser.add_argument("--linux", type=Path, help="Linux results directory")
    parser.add_argument("--suite", choices=["all", "standard", "stream", "smoke"], default="all")
    parser.add_argument("--into", type=Path, required=True)
    parser.add_argument(
        "--stage",
        type=Path,
        help="Check against this build directory (required for moved standard or all results)",
    )
    args = parser.parse_args()
    try:
        combine(args.mac, args.linux, args.suite, args.into.resolve(), args.stage)
    except (OSError, ValueError, EOFError) as error:
        parser.error(str(error))
    except (KeyError, TypeError, IndexError, AttributeError, ArithmeticError) as error:
        parser.error(f"Malformed benchmark data. Check the input files ({error}).")
