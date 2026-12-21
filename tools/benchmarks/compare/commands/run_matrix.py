#!/usr/bin/env python3
"""One clean process per observation. Refuse partial, overwritten or mixed runs."""

import argparse
import gzip
import hashlib
import http.client
import json
import os
import platform
import signal
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

from plan import BLOCKS, TARGETS, filename, matrix, plan_id

ROOT = Path(__file__).resolve().parents[1]


def check(condition, why):
    if not condition:
        raise ValueError(why)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def artifacts(bench):
    paths = [p for p in (bench / "bin").glob("bench_*") if p.is_file()]
    for root in ["driver", "servers", "fixtures", "commands", "sdk"]:
        for ref in (ROOT / root).rglob("*"):
            if set(ref.parts) & {"node_modules", ".venv", ".git", "target", "__pycache__"}:
                continue
            if not ref.is_file() or "__pycache__" in ref.parts or ref.name.startswith("."):
                continue
            path = bench / ref.relative_to(ROOT)
            check(
                path.is_file() and digest(ref) == digest(path),
                f"Build input differs from package: {ref.relative_to(ROOT)}",
            )
            paths.append(path)
    binary = {str(p.relative_to(bench)): digest(p) for p in sorted(paths)}
    return binary


def utcnow():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def machine():
    if sys.platform == "darwin":
        return dict(utc=utcnow(), load=os.getloadavg(), cpus=os.cpu_count())
    data = dict(utc=utcnow(), load=os.getloadavg(), cpus=len(os.sched_getaffinity(0)))
    for line in Path("/proc/meminfo").read_text().splitlines():
        if line.startswith("MemAvailable:"):
            data["mem_avail_kb"] = int(line.split()[1])
    pressure = Path("/proc/pressure/cpu")
    if pressure.exists():
        for row in pressure.read_text().splitlines():
            cat, *pairs = row.split()
            data["psi_" + cat] = {k: float(v) for k, v in (p.split("=") for p in pairs)}
    for row in Path("/proc/self/cgroup").read_text().splitlines():
        if row.startswith("0::/"):
            location = Path("/sys/fs/cgroup") / row[4:]
            for key in ("cpu.weight", "cpu.max"):
                f = location / key
                if f.is_file():
                    data[key] = f.read_text().strip()
    return data


def cmd(bench, t):
    if t.startswith("typescript"):
        return [os.environ["NODE_BIN"], bench / "servers/typescript/server.mjs"]
    if t.startswith("python"):
        return [bench / "servers/python/.venv/bin/python", bench / "servers/python/server.py"]
    name = {"pascal-3.2.4": "pascal_324", "pascal-3.3.1": "pascal_331"}.get(t, t.split("-")[0])
    return [bench / "bin" / ("bench_" + name)]


def wait_ready(port, proc):
    request = {
        "id": 1,
        "jsonrpc": "2.0",
        "method": "server/discover",
        "params": {
            "_meta": {
                "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                "io.modelcontextprotocol/clientCapabilities": {},
            }
        },
    }
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
        "MCP-Protocol-Version": "2026-07-28",
        "Mcp-Method": "server/discover",
    }
    end = time.monotonic() + 15
    while time.monotonic() < end:
        check(proc.poll() is None, "server stopped during startup")
        c = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        try:
            c.request("POST", "/mcp", body=json.dumps(request), headers=headers)
            response = c.getresponse()
            body = response.read()
            check(
                response.status == 200 and b"supportedVersions" in body and b"2026-07-28" in body,
                f"unexpected readiness reply ({response.status})",
            )
            return
        except (ConnectionError, TimeoutError):
            time.sleep(0.01)
        finally:
            c.close()
    raise TimeoutError("missing discovery response")


@contextmanager
def http_backend(server, env, err):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    p = subprocess.Popen(
        server + ["--transport", "http", "--port", str(port)],
        stdin=subprocess.DEVNULL,
        stdout=err,
        stderr=err,
        env=env,
    )
    usage = {}
    try:
        wait_ready(port, p)
        yield ["--url", f"http://127.0.0.1:{port}/mcp", "--server-pid", str(p.pid)], (p.pid, usage)
        check(p.poll() is None, "server exited early")
    finally:
        if p.poll() is None:
            p.terminate()
        if p.returncode is None:
            deadline = time.monotonic() + 3
            while True:
                pid, status, ru = os.wait4(p.pid, os.WNOHANG)
                if pid:
                    p.returncode = os.waitstatus_to_exitcode(status)
                    usage["max_rss"] = int(ru.ru_maxrss / (1024 if sys.platform == "darwin" else 1))
                    break
                if time.monotonic() >= deadline:
                    p.kill()
                time.sleep(0.003)


def measure(bench, raw, cell, errorlog):
    name, kind, w = cell["target"], cell["kind"], cell["workload"]
    cfg = ["--fixtures", bench / "fixtures"]
    server = cmd(bench, name) + ["--mode", cell.get("server", "full")] + cfg
    driver = [bench / "bin/bench_driver", "--workload", w, "--oracle", raw / "oracle.json"] + cfg
    env = dict(os.environ, NODE_ENV="production")

    def run(args):
        result = subprocess.run(
            args,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=errorlog,
            check=True,
            env=env,
            timeout=125,
        )
        return json.loads(result.stdout)

    if kind == "dispatch":
        wu, it = str(cell["warmup"]), str(cell["iterations"])
        counts = (
            ["--dispatch-warmup", wu, "--dispatch-iters", it] if name.startswith("go-") else [wu, it]
        )
        return run(server + ["--dispatch-bench", w] + counts)
    if kind in ("warm", "cold"):
        sizes = (
            ["--reps", "1"]
            if kind == "cold"
            else ["--iters", str(cell["iterations"]), "--warmup", str(cell["warmup"])]
        )
        return run(
            driver + ["--mode", "local-" + kind] + sizes + ["--"] + server + ["--transport", "stdio"]
        )
    load = str(cell["load"])
    if kind == "ramp":
        counts = [
            "--concurrency",
            load,
            "--iters",
            str(cell["iterations"]),
            "--warmup",
            str(cell["warmup"]),
        ]
    else:
        counts = [
            "--target-rps",
            load,
            "--max-inflight",
            "128",
            "--warmup-sec",
            str(cell["warmup_s"]),
            "--dur-sec",
            str(cell["duration_s"]),
        ]
    with http_backend(server, env, errorlog) as (flags, (pid, usage)):
        data = run(driver + flags + ["--mode", "http-" + kind, "--conn-mode", cell["conn"]] + counts)
        data["server_pid"] = pid
    data["server_peak_kb"] = usage["max_rss"]
    return data


def validate(cell, m):
    check(
        not m.get("error") and "errors" in m and m.get("ok", 0) > 0,
        "unusable cell "
        + str({k: m.get(k) for k in ("ok", "errors", "error", "error_types", "last_error")}),
    )
    n, kind = m["ok"], cell["kind"]
    if kind in ("ramp", "rate"):
        check(m["acquisitions"] >= n and 0 <= m["reused"] <= m["acquisitions"], "connection accounting")
        check(cell["conn"] != "fresh" or m["reused"] == 0, "fresh connection reused")
        for phase in (m, m["warmup"]):
            types = phase["error_types"]
            stalls = phase["timeout_samples"] or []
            check(
                phase["ok"] > 0
                and set(types) <= {"timeout"}
                and phase["errors"] == sum(types.values()) == len(stalls),
                "failed HTTP validation or unaccounted request: " + str(types),
            )
            check(
                len({t["id"] for t in stalls}) == len(stalls)
                and all(t["service_ns"] > 0 and t["lag_ns"] >= 0 for t in stalls),
                "missing timeout timing",
            )
    else:
        check(m["errors"] == 0, "failed local attempt")
    if kind == "cold":
        check(len(m["samples"]) == n == 1 and m["samples"][0]["ok"], "invalid cold record")
        check(
            m["samples"][0]["total_ttfr_ms"] > 0 and m["samples"][0]["idle_rss_kb"] > 0,
            "invalid cold timing or RSS",
        )
    elif kind == "dispatch":
        check(n == cell["iterations"] == len(m["latencies_us"]), "dispatch count")
        check(
            abs(sum(m["latencies_us"]) / 1000 - m["elapsed_dispatch_ms"]) < n * 0.00001 + 0.02,
            "dispatch counter",
        )
    elif kind == "rate":
        check(n + m["errors"] == round(cell["load"] * cell["duration_s"]), "incomplete schedule")
        check(
            m["warmup"]["ok"] + m["warmup"]["errors"] == round(cell["load"] * cell["warmup_s"]),
            "incomplete warmup schedule",
        )
        arrays = [m["raw_" + k + "_ns"] for k in ("service", "lag", "schedule")]
        check(all(len(vals) == n for vals in arrays), "raw sample counts")
        check(
            all(s + l == total for s, l, total in zip(*arrays)),
            "service + lag must equal scheduled time",
        )
    else:
        check(n == len(m["raw_ns"]), "missing raw samples")
        if kind == "ramp":
            check(n + m["errors"] == cell["iterations"], "incomplete HTTP batch")
            check(m["warmup"]["ok"] + m["warmup"]["errors"] == cell["warmup"], "incomplete HTTP warmup")
        if kind == "warm":
            check(n == cell["iterations"] and m.get("aborted") == 0, "warm sequence incomplete")
            if cell["workload"] == "snapshot_trace":
                check(
                    n == len(m["component_ns"])
                    and all(
                        sum(x) == tot and len(x) == 3 for x, tot in zip(m["component_ns"], m["raw_ns"])
                    ),
                    "invalid image sequence",
                )
    if kind in ("rate", "ramp"):
        check(
            m["server_rss_kb"] > 0 and m["server_peak_kb"] > 0 and m["duration_s"] > 0,
            "missing HTTP stats",
        )
        check(m["workload"] == cell["workload"] and m["conn_mode"] == cell["conn"], "HTTP mode mismatch")
    if kind == "warm":
        check(m["idle_rss_kb"] > 0 and m["peak_rss_kb"] > 0, "missing stdio RSS")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bench-dir", required=True, type=Path)
    p.add_argument("--out-dir", required=True, type=Path)
    p.add_argument("--smoke", action="store_true")
    p.add_argument("--block", choices=BLOCKS, help="Run one whole block of the full matrix")
    a = p.parse_args()
    check(
        (platform.system(), platform.machine()) in (("Linux", "x86_64"), ("Darwin", "arm64")),
        "native platform required",
    )
    check(
        sys.platform == "darwin" or os.sysconf("SC_CLK_TCK") == 100,
        "driver assumes 100 ticks per second",
    )
    check(not (a.smoke and a.block), "split only the full run")
    bench, raw = a.bench_dir.resolve(), (a.out_dir / "raw").resolve()
    check(ROOT not in raw.parents or ROOT / "output" in raw.parents, "use isolated outputs")
    check(
        Path(os.environ["HOME"]).is_relative_to(bench), "use the isolated environment in run_matrix.sh"
    )
    contract = json.loads((raw / "contracts.json").read_text())
    check(
        contract["driver_assertions"] == 444 and set(contract["targets"]) == set(TARGETS),
        "verify all targets first",
    )
    plan = matrix(a.smoke)
    info = {
        "mode": "smoke" if a.smoke else "full",
        "count": len(plan),
        "id": plan_id(plan),
        "oracle_sha256": digest(raw / "oracle.json"),
        "contracts_sha256": digest(raw / "contracts.json"),
        "inputs": artifacts(bench),
    }
    directory = raw / "cells"
    directory.mkdir(exist_ok=True, mode=0o700)
    dest = raw / "plan.json"
    if dest.exists():
        check(json.loads(dest.read_text()) == info, "inputs changed since the first block")
    else:
        dest.write_text(json.dumps(info, indent=2) + "\n")
    jobs = [s for s in plan if not a.block or s["block"] == a.block]
    check(
        jobs and not any((directory / filename(x)).exists() for x in jobs),
        "no jobs or cells already exist",
    )
    for i, s in enumerate(jobs):
        f = directory / filename(s)
        entry = {"plan": s, "before": machine()}
        with tempfile.TemporaryFile() as err:
            try:
                entry["observed"] = measure(bench, raw, s, err)
                entry["after"] = machine()
                validate(s, entry["observed"])
            except BaseException as e:
                entry["after"] = machine()
                err.seek(0)
                entry["failure"] = str(e).replace(str(bench), "<bench>")[:400]
                failure = f.with_suffix(".failed")
                failure.write_text(json.dumps(entry) + "\n")
                print("Stopped", f.name, entry["failure"], file=sys.stderr)
                print(err.read()[-700:].decode(errors="replace"), file=sys.stderr)
                raise
        with gzip.open(f, "xt", compresslevel=3, encoding="utf-8") as stream:
            json.dump(entry, stream, separators=(",", ":"), allow_nan=False)
        metrics = entry["observed"]
        if (i + 1) % 10 == 0 or i + 1 == len(jobs):
            print(
                f"{utcnow()} | {s['block']} {i + 1}/{len(jobs)} | {s['index']:04d} "
                f"{s['target']} {s['workload']} ok={metrics['ok']} errors={metrics['errors']} "
                f"weight={entry['before'].get('cpu.weight', '?')}",
                flush=True,
            )
    print("MATRIX_BLOCK_DONE", a.block or "all", len(jobs), info["id"], flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    main()
