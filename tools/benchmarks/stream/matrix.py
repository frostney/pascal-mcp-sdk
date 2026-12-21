#!/usr/bin/env python3
"""One fresh server process per case and run. Verify all six first."""

import datetime
import gzip
import json
import os
import platform
import signal
import shutil
import subprocess
import sys
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
ROOT = BASE / "compare"
sys.path[:0] = [str(BASE), str(ROOT / "commands")]
from stream.results import BUILDS, COPIES, require, schedule, validate
from plan import NATIVE
from run_matrix import machine

from inputs import NODE_VERSION, digest, verify


def commands():
    items = {key: [str(ROOT / "bin" / ("stream_" + stem))] for key, stem in NATIVE.items()}
    items["python"] = [
        str(ROOT / "servers/python/.venv/bin/python"),
        str(ROOT / "servers/python/stream.py"),
    ]
    items["typescript"] = [
        os.environ.get("NODE_BIN", "node"),
        str(ROOT / "servers/typescript/stream.mjs"),
    ]
    require(set(items) == set(BUILDS), "stream server list differs from schedule")
    return items


def snapshot():
    verify(BASE)
    host = (platform.system(), platform.machine())
    if host not in [("Darwin", "arm64"), ("Linux", "x86_64")]:
        raise RuntimeError("Run on native macOS arm64 or Linux x86-64")
    binaries = [
        f"{prefix}_{stem}" for prefix in ("bench", "stream") for stem in ("driver", *NATIVE.values())
    ]
    hashes = {f: digest(ROOT / "bin" / f) for f in binaries}
    for staged, file in COPIES.items():
        require(
            digest(BASE / "stream/servers" / file) == digest(ROOT / staged),
            f"edited staged server {staged}",
        )
    node = subprocess.check_output([commands()["typescript"][0], "-v"], text=True).strip()
    require(node == NODE_VERSION, "wrong Node runtime")
    return dict(
        host=host[0], arch=host[1], node=node, inputs=digest(BASE / "inputs.json"), binaries=hashes
    )


def write(path, payload):
    with path.open("x") as f:
        json.dump(payload, f, indent=2, allow_nan=False)
        f.write("\n")


def stop_trial(proc):
    """Terminate the driver and its server, draining both pipes after a timeout."""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            break
        if sig == signal.SIGTERM:
            try:
                return proc.communicate(timeout=6)
            except subprocess.TimeoutExpired:
                continue
    return proc.communicate()


def trial(folder, plan, smoke):
    r, case, c, b = plan
    target = folder / f"{r}-{case}-{c}-{b}"
    args = [str(ROOT / "bin/stream_driver"), "-case", case, "-clients", str(c)]
    if smoke:
        args.append("-smoke")
    started = machine()
    proc = subprocess.Popen(
        args + ["--"] + commands()[b],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        stdin=subprocess.DEVNULL,
        start_new_session=True,
    )
    timed_out = False
    try:
        raw, err = proc.communicate(timeout=105)
    except subprocess.TimeoutExpired:
        timed_out = True
        raw, err = stop_trial(proc)
        err += b"\nStreaming trial timed out after 105 seconds.\n"
    except BaseException:
        stop_trial(proc)
        raise
    if err:
        target.with_suffix(".stderr").write_bytes(err)
    try:
        require(not timed_out, f"Streaming trial timed out. See {target.name}.stderr")
        data = json.loads(raw)
        require(proc.returncode == 0, str(data.get("error", "missing output")))
        validate(plan, data, smoke)
    except Exception:
        target.with_suffix(".failed").write_bytes(raw)
        print(str(plan), err[-800:].decode(errors="replace"), file=sys.stderr)
        raise
    with gzip.open(str(target) + ".json.gz", "xt", compresslevel=3) as f:
        json.dump(
            {"plan": plan, "before": started, "after": machine(), "data": data},
            f,
            separators=(",", ":"),
            allow_nan=False,
        )
    if case == "verify":
        print(
            "OK",
            b,
            "discovery, schemas, greeting, ordered SSE, result, disconnect outcome",
            data["streams"][1]["exit"],
            "and recovery",
            flush=True,
        )


def main(mode):
    if mode == "prepare":
        verify(BASE)
        for staged, file in COPIES.items():
            target = ROOT / staged
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(BASE / "stream/servers" / file, target)
        return
    current = snapshot()
    build = BASE / "build.json"
    if mode == "built":
        write(build, current)
        print("BUILT", current["host"], current["arch"], current["inputs"])
        return
    require(json.loads(build.read_text()) == current, "build or inputs changed")
    output = BASE / "results"
    output.mkdir(mode=0o700, exist_ok=True)
    for key in ("build.json", "inputs.json"):
        target = output / key
        if target.exists():
            require(digest(BASE / key) == digest(target), "mixed evidence")
        else:
            target.write_bytes((BASE / key).read_bytes())
    if mode == "check":
        return
    require(mode in ("verify", "smoke", "full"), "unknown run mode")
    folder = output / ("stream-" + mode)
    folder.mkdir(mode=0o700)
    for spec in schedule("verify"):
        trial(folder, spec, False)
    if mode == "verify":
        return
    plan = schedule(mode)
    write(folder / "plan.json", dict(mode=mode, plan=plan, build=current))
    for i, spec in enumerate(plan):
        trial(folder, spec, mode == "smoke")
        if (i + 1) % 6 == 0:
            now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
            print(now, i + 1, "/", len(plan), spec[:3], flush=True)
    require(snapshot() == current, "inputs changed during measurement")
    write(folder / "complete.json", {f.name: digest(f) for f in sorted(folder.glob("*.json.gz"))})


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    main(sys.argv[1])
