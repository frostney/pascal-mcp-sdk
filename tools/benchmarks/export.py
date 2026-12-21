import gzip
import json
import sys
from pathlib import Path

src = Path(__file__).resolve().parent / "compare"
sys.path.insert(0, str(src / "commands"))
from plan import filename, matrix, plan_id
from run_matrix import digest, validate


def at(ms, p):
    return sorted(ms)[int((len(ms) - 1) * p)]


labels = {
    "pascal-3.2.4": "pascal324",
    "pascal-3.3.1": "pascal331",
    "rust-3.15.0": "rust",
    "go-1.9.1": "go",
    "python-2.3.0": "python",
    "typescript-2.5.0": "typescript",
}
jobs = {
    "greet": "greet",
    "search": "search",
    "clip_info_dense": "events",
    "snapshot_medium": "png",
    "snapshot_large": "large",
    "snapshot_trace": "sequence",
}


def read(p, host, smoke):
    raw = p / "raw"
    plan = matrix(smoke)
    proof = json.loads((raw / "plan.json").read_bytes())
    assert proof["id"] == plan_id(plan) and proof["count"] == len(plan)
    assert proof["mode"] == ("smoke" if smoke else "full")
    assert proof["oracle_sha256"] == digest(raw / "oracle.json") and proof["contracts_sha256"] == digest(
        raw / "contracts.json"
    )
    assert len(list((raw / "cells").glob("*.gz"))) == len(plan)
    assert not list((raw / "cells").glob("*.failed"))
    assert json.load(open(raw / "contracts.json"))["driver_assertions"] == 444
    if not smoke:
        for k, v in proof["inputs"].items():
            if not k.startswith("bin/"):
                assert v == digest(src / k), k
    for cell in plan:
        m = json.loads(gzip.open(raw / "cells" / filename(cell)).read())
        assert m["plan"] == cell
        a = m["observed"]
        validate(cell, a)
        k = cell["kind"]
        domain = k in ("ramp", "rate")
        stats = dict(
            platform=host,
            build=labels[cell["target"]],
            mode=k,
            task=cell["server"] if k == "cold" else jobs[cell["workload"]],
            policy=cell.get("conn", ""),
            load=cell.get("load", ""),
            run=cell["run"],
            ok=a["ok"],
            failed=a["errors"],
            warmup_failed=a["warmup"]["errors"] if domain else 0,
        )
        stats.update(
            first_ms="",
            p50_ms="",
            p95_ms="",
            p99_ms="",
            max_ms="",
            seconds="",
            acquisitions="",
            reused="",
            lag_p99_ms="",
            scheduled_p99_ms="",
        )
        if k == "cold":
            (item,) = a["samples"]
            assert item["ok"] and a["errors"] == 0
            stats.update(
                first_ms=item["total_ttfr_ms"], rss_kib=item["idle_rss_kb"], peak_kib=item["peak_rss_kb"]
            )
        else:
            times = a["raw_service_ns" if k == "rate" else "raw_ns"]
            summary = a["service_latency" if k == "rate" else "latency"]
            assert len(times) == a["ok"]
            times = sorted(times)
            for n in (50, 95, 99, 100):
                field = f"p{n}_ms" if n < 100 else "max_ms"
                stats[field] = times[int(n / 100 * (len(times) - 1))] / 1e6
                assert abs(summary[field] - stats[field]) < 1e-8, (summary, stats)
            if domain:
                stats.update(seconds=a["duration_s"], reused=a["reused"], acquisitions=a["acquisitions"])
                assert (
                    abs(a["ok"] / a["duration_s"] - a["rps" if k == "ramp" else "achieved_rps"]) < 1e-8
                )
                if k == "rate":
                    stats.update(
                        lag_p99_ms=at(a["raw_lag_ns"], 0.99) / 1e6,
                        scheduled_p99_ms=at(a["raw_schedule_ns"], 0.99) / 1e6,
                    )
            stats.update(
                rss_kib=a["idle_rss_kb"], peak_kib=a["server_peak_kb" if domain else "peak_rss_kb"]
            )
        stats.update(after_kib="", exit_peak_kib="")
        if k != "cold":
            after = a["server_rss_kb" if domain else "after_rss_kb"]
            assert a["tree_size" if domain else "procs"] == 1 and after > 0
            stats.update(after_kib=after, exit_peak_kib=stats["peak_kib"])
            stats["peak_kib"] = max(after, stats["peak_kib"], stats["rss_kib"])
        assert stats["rss_kib"] > 0 and stats["peak_kib"] > 0
        yield stats
