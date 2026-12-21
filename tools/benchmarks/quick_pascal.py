#!/usr/bin/env python3
"""Exercise a tagged SDK with one local FPC and the Python standard library."""

import argparse
import base64
import contextlib
import hashlib
import http.client
import itertools
import json
import os
import platform
import select
import shutil
import socket
import subprocess
import tempfile
import time
from pathlib import Path

from stage import HERE, stage

VERSION = "2026-07-28"
IDS = itertools.count(1)
CLOCK = time.perf_counter_ns


def check(condition, detail):
    if not condition:
        raise ValueError(detail)


def request(tool=None, method="tools/call", **args):
    serial = next(IDS)
    meta = {
        "io.modelcontextprotocol/protocolVersion": VERSION,
        "io.modelcontextprotocol/clientCapabilities": {},
    }
    if tool == "progress":
        meta["progressToken"] = f"t-{serial}"
    params = {"_meta": meta}
    if tool:
        params.update(name=tool, arguments=args)
    return serial, json.dumps(
        {"jsonrpc": "2.0", "id": serial, "method": method, "params": params}, separators=(",", ":")
    ).encode()


def reply(serial, message):
    check(
        isinstance(message, dict)
        and message.get("jsonrpc") == "2.0"
        and message.get("id") == serial
        and "error" not in message
        and isinstance(message.get("result"), dict)
        and not message["result"].get("isError"),
        "Unexpected JSON-RPC response",
    )
    return message["result"]


def stats(label, samples, results):
    values = sorted(samples)
    p50, p95 = (values[int((len(values) - 1) * q)] / 1e6 for q in (0.50, 0.95))
    results[label] = {"p50_ms": p50, "p95_ms": p95, "samples_ns": samples}
    print(f"{label:26} {len(values):4d}  {p50:10.3f}  {p95:10.3f}")


@contextlib.contextmanager
def launch(command):
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()


def stdio(binary, fixtures, results):
    sizes = json.loads((fixtures / "manifest.json").read_bytes())["snapshot"]
    images = {v["width"]: v["sha256"] for v in sizes.values()}
    cases = {
        "Greeting": [("greet", {"name": "Ada"})],
        "Search": [("search", {"query": "pascal"})],
        "Recording": [("clip_info", {"path": "dense.mp4"})],
        "Medium PNG": [("screenshot", {"maxWidth": 2000})],
        "Large PNG": [("screenshot", {})],
    }
    cases["Screenshot + two clicks"] = cases["Medium PNG"] + [("click", {"px": 1678, "py": 937})] * 2

    with launch([binary, "--fixtures", fixtures]) as process:

        def exchange(wire):
            process.stdin.write(wire + b"\n")
            process.stdin.flush()
            check(select.select([process.stdout], [], [], 10)[0], "Timed out waiting for stdio")
            return process.stdout.readline()

        for method in ("server/discover", "tools/list"):
            key, wire = request(method=method)
            result = reply(key, json.loads(exchange(wire)))
            if method == "server/discover":
                check(VERSION in result["supportedVersions"], "Unsupported protocol")
            else:
                expected = {
                    "greet",
                    "search",
                    "clip_info",
                    "clip_info_fs",
                    "clip_info_precomputed",
                    "click",
                    "screenshot",
                }
                check(
                    len(result["tools"]) == 7 and {t["name"] for t in result["tools"]} == expected,
                    "Unexpected tool list",
                )

        # Validate all seven recordings outside the timed sequence.
        cases_file = fixtures.parent / "protocol/references/video.json"
        for name, expected in json.loads(cases_file.read_bytes()).items():
            for method in ("clip_info", "clip_info_precomputed", "clip_info_fs"):
                key, wire = request(method, path=str(fixtures / "video" / (name + ".mp4")))
                value = reply(key, json.loads(exchange(wire)))
                result = {
                    "structured": value["structuredContent"],
                    "summary": value["content"][0]["text"],
                }
                normalized = json.loads(json.dumps(result).replace(str(fixtures), "<fixtures>"))
                check(normalized == expected, f"Recording mismatch for {name} with {method}")

        for name, steps in cases.items():
            times = []
            for _ in range(21):
                batch = [request(tool, **args) for tool, args in steps]
                start = CLOCK()
                lines = [exchange(wire) for _, wire in batch]
                times.append(CLOCK() - start)
                for (tool, args), (key, _), line in zip(steps, batch, lines):
                    result = reply(key, json.loads(line))
                    parts = result["content"]
                    if tool == "greet":
                        check(parts[0]["text"] == "Hello, Ada!", "Wrong greeting")
                    elif tool == "search":
                        obj = result["structuredContent"]
                        check(obj["total"] == 64 and len(obj["items"]) == 20, "Wrong search result")
                    elif tool == "clip_info":
                        obj = result["structuredContent"]
                        check(
                            obj["pointer_samples"] == 600 and obj["usable_clicks"] == 8,
                            "Wrong event counts",
                        )
                    else:
                        if tool == "click":
                            check(
                                parts[0]["text"].endswith("native (3020, 1686)"), "Wrong click mapping"
                            )
                        width = 2000 if tool == "click" else args.get("maxWidth", 3600)
                        data = next(p["data"] for p in parts if p["type"] == "image")
                        png = base64.b64decode(data, validate=True)
                        check(hashlib.sha256(png).hexdigest() == images[width], "Wrong image bytes")
            stats(name, times[1:], results)


def progress(port, trial):
    count = 101 if trial else 11
    serial, body = request("progress", count=count, pause=20, trial=trial)
    headers = {
        "MCP-Protocol-Version": VERSION,
        "Mcp-Method": "tools/call",
        "Mcp-Name": "progress",
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
    }
    times = []
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=8)) as client:
        start = CLOCK()
        client.request("POST", "/mcp", body, headers)
        with client.getresponse() as response:
            check(
                response.status == 200 and response.headers.get_content_type() == "text/event-stream",
                "Expected an HTTP event stream",
            )
            # The Pascal transport sends one data line per event.
            data = None
            for line in response:
                if line.startswith(b"data:"):
                    data = line[5:].strip()
                if line.strip() or not data:
                    continue
                now = CLOCK()
                msg = json.loads(data)
                data = None
                if msg.get("method") == "notifications/progress":
                    params = msg["params"]
                    check(
                        params["progressToken"] == f"t-{serial}"
                        and params["total"] == count
                        and params["progress"] == len(times) + 1,
                        "Invalid progress event",
                    )
                    times.append(now - start)
                    if trial and len(times) == 3:
                        return CLOCK()
                else:
                    check(
                        not trial
                        and len(times) == count
                        and reply(serial, msg)["content"][0]["text"] == "done",
                        "Incomplete stream",
                    )
                    return times
    raise ValueError("Stream ended before the final reply")


def streaming(binary, results):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        host, port = sock.getsockname()
    with launch([binary, str(port)]) as server:
        deadline = time.monotonic() + 10
        while True:
            try:
                with socket.create_connection((host, port), timeout=1):
                    break
            except ConnectionRefusedError:
                check(
                    server.poll() is None and time.monotonic() < deadline, "HTTP server failed to start"
                )
                time.sleep(0.02)
        first, gaps, exits = [], [], []
        for trial in range(1, 6):
            start = progress(port, trial)
            check(select.select([server.stdout], [], [], 5)[0], "No handler exit after disconnect")
            label, number, outcome = server.stdout.readline().decode().split()
            exits.append(CLOCK() - start)
            check(
                (label, number) == ("exit", str(trial))
                and outcome in ("cancelled", "completed", "interrupted"),
                "Unexpected handler exit",
            )
            times = progress(port, 0)
            first.append(times[0])
            gaps.extend(b - a for a, b in zip(times, times[1:]))
        stats("First progress event", first, results)
        stats("Time between updates", gaps, results)
        stats("Disconnect to handler exit", exits, results)


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repo", type=Path, default=HERE.parents[1])
    p.add_argument("--version", required=True)
    p.add_argument("--commit", help="Require the tag to resolve to this full commit SHA")
    p.add_argument("--output", type=Path, help="Save timing samples to a new JSON file")
    p.add_argument("--fpc", default="fpc", help="Path to an installed FPC executable")
    args = p.parse_args()
    if args.output and (args.output.exists() or not args.output.parent.is_dir()):
        p.error("--output must name a new file in an existing directory")
    fpc = shutil.which(args.fpc)
    if not fpc:
        p.error("FPC is missing. Set --fpc to the compiler executable")
    fpc = os.path.abspath(fpc)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / "bench"
        frozen = stage(args.repo, args.version, base, args.commit)
        compare = base / "compare"
        sdk = compare / "sdk"
        build = base / "bin"
        build.mkdir()
        compiler = subprocess.check_output([fpc, "@lwpt.cfg", "-iW"], cwd=sdk, text=True).strip()
        print(f"SDK {args.version} {frozen['commit']}   FPC {compiler}")
        for src in (compare / "servers/pascal/bench_server.pas", base / "stream/servers/stream.pas"):
            run = subprocess.run(
                [
                    fpc,
                    "@lwpt.cfg",
                    "-B",
                    "-O3",
                    "-dPRODUCTION",
                    "-CX",
                    "-XX",
                    "-Xs",
                    "-FU" + str(build),
                    "-FE" + str(build),
                    src,
                ],
                cwd=sdk,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
            )
            if run.returncode:
                raise SystemExit(run.stdout.decode(errors="replace"))
        print("Local Python client        Runs    p50 (ms)    p95 (ms)")
        results = {}
        stdio(build / "bench_server", compare / "fixtures", results)
        streaming(build / "stream", results)
        if args.output:
            report = {
                "suite": "pascal-quick",
                "client": "Python " + platform.python_version(),
                "platform": platform.system(),
                "arch": platform.machine(),
                "fpc": compiler,
                "release": frozen["release"],
                "commit": frozen["commit"],
                "results": results,
            }
            with args.output.open("x", encoding="utf-8") as out:
                json.dump(report, out, indent=2)
                out.write("\n")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError, http.client.HTTPException) as error:
        raise SystemExit(f"Benchmark failed. {error}") from error
