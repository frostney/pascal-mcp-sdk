"""Exercise the real schedules and CSV calculations without running a benchmark."""

import gzip
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import export
from stream import matrix, results
from run_matrix import check_home, validate

MS = 1_000_000


def standard_sample(cell):
    """Descending 1 ms steps give known lower-rank percentiles for every batch size."""
    kind = cell["kind"]
    if kind == "cold":
        sample = dict(ok=True, total_ttfr_ms=2.5, idle_rss_kb=100, peak_rss_kb=160)
        return dict(ok=1, errors=0, samples=[sample])
    count = cell.get("iterations", 32)
    times = [i * MS for i in range(count, 0, -1)]
    summary = {
        4: (2, 3, 3, 4),
        8: (4, 7, 7, 8),
        32: (16, 30, 31, 32),
    }[count]
    latency = dict(zip(("p50_ms", "p95_ms", "p99_ms", "max_ms"), summary))
    row = dict(ok=count, errors=0, idle_rss_kb=100)
    if kind == "warm":
        row.update(raw_ns=times, latency=latency, aborted=0, procs=1, peak_rss_kb=120, after_rss_kb=130)
        if cell["workload"] == "snapshot_trace":
            row["component_ns"] = [[n - 2, 1, 1] for n in times]
        return row
    row.update(
        error_types={},
        timeout_samples=[],
        content_type="application/json; charset=utf-8",
        acquisitions=count,
        reused=0,
        tree_size=1,
        server_rss_kb=115,
        server_peak_kb=140,
        duration_s=0.25,
        workload=cell["workload"],
        conn_mode=cell["conn"],
        warmup=dict(ok=cell.get("warmup", 16), errors=0, error_types={}, timeout_samples=[]),
    )
    if kind == "ramp":
        row.update(raw_ns=times, latency=latency, rps=count * 4)
    else:
        row.update(
            raw_service_ns=times,
            raw_lag_ns=[MS] * count,
            raw_schedule_ns=[t + MS for t in times],
            service_latency=latency,
            achieved_rps=count * 4,
        )
    return row


def stream(index, ticks, end_ms):
    return dict(id=index, start_ns=1, event_ns=[t * MS for t in ticks], end_ns=end_ms * MS)


class Measurements(unittest.TestCase):
    def test_schedules(self):
        self.assertEqual((len(export.matrix(True)), len(export.matrix())), (108, 1008))
        self.assertEqual((len(results.schedule("smoke")), len(results.schedule("full"))), (48, 288))
        self.assertEqual(set(export.labels.values()), set(results.BUILDS))
        self.assertEqual(set(matrix.commands()), set(results.BUILDS))

    def test_linked_work_directory_resolves_the_same_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            parent = Path(tmp)
            real = parent / "staged"
            (real / "home").mkdir(parents=True)
            alias = parent / "link"
            alias.symlink_to(real, target_is_directory=True)
            with patch.dict(os.environ, HOME=str(alias / "home")):
                check_home(real.resolve())
                with self.assertRaisesRegex(ValueError, "isolated environment"):
                    check_home(parent / "other")

    def test_standard_runs_reject_stream_framing(self):
        cell = next(c for c in export.matrix(True) if c["kind"] == "ramp")
        observed = standard_sample(cell)
        observed["content_type"] = "text/event-stream"
        with self.assertRaisesRegex(ValueError, "HTTP JSON"):
            validate(cell, observed)

    def test_standard_csv(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        raw = Path(tmp.name) / "raw"
        (raw / "cells").mkdir(parents=True)
        plan = export.matrix(True)
        (raw / "oracle.json").write_text("{}")
        (raw / "contracts.json").write_text('{"driver_assertions": 444}')
        proof = dict(
            id=export.plan_id(plan),
            count=len(plan),
            mode="smoke",
            oracle_sha256=export.digest(raw / "oracle.json"),
            contracts_sha256=export.digest(raw / "contracts.json"),
        )
        (raw / "plan.json").write_text(json.dumps(proof))
        for cell in plan:
            with gzip.open(raw / "cells" / export.filename(cell), "wt") as f:
                json.dump(dict(plan=cell, observed=standard_sample(cell)), f)

        rows = list(export.read(raw.parent, "linux", True))
        self.assertEqual(len(rows), 108)
        header = (
            "platform build mode task policy load run ok failed warmup_failed first_ms p50_ms "
            "p95_ms p99_ms max_ms seconds acquisitions reused lag_p99_ms scheduled_p99_ms "
            "rss_kib peak_kib after_kib exit_peak_kib"
        ).split()
        for row in rows:
            self.assertEqual(list(row), header)
            kind = row["mode"]
            if kind == "cold":
                self.assertEqual((row["first_ms"], row["p50_ms"]), (2.5, ""))
            else:
                self.assertEqual(row["p99_ms"], {"warm": 3, "ramp": 7, "rate": 31}[kind])
            if kind == "warm":
                self.assertEqual((row["peak_kib"], row["exit_peak_kib"]), (130, 120))
            if kind == "rate":
                self.assertEqual((row["lag_p99_ms"], row["scheduled_p99_ms"]), (1, 32))

    def test_streaming_csv(self):
        def row(case, clients, samples, greetings=()):
            data = dict(
                case=case,
                clients=clients,
                peak_kib=120,
                streams=samples,
                greetings=list(greetings),
                duration_ns=2_000 * MS,
            )
            return results.summarize("linux", (1, case, clients, "go"), data, True)

        ticks = [1, 2, 7, 13, 20, 28, 37, 47, 58, 98, 139]
        paced = row("paced", 1, [stream(1, ticks, 142), stream(2, ticks, 140)])
        self.assertEqual(
            " ".join(paced),
            (
                "platform build scenario clients run streams events greetings peak_kib "
                "first_p50_ms first_p95_ms gap_p50_ms gap_p95_ms gap_p99_ms bunched late "
                "seconds lag_p99_ms cancelled interrupted completed p50_ms p95_ms p99_ms max_ms"
            ),
        )
        self.assertEqual((paced["first_p50_ms"], paced["gap_p50_ms"], paced["gap_p99_ms"]), (1, 8, 41))
        self.assertEqual((paced["bunched"], paced["late"], paced["p99_ms"]), (2, 2, 140))
        burst = row("burst", 32, [stream(i, range(1, 65), 65) for i in range(32)])
        self.assertEqual((burst["events"], burst["seconds"]), (2048, 2))
        calls = [
            dict(id=i, scheduled_ns=i * 10 * MS, start_ns=(i * 10 + 2) * MS, end_ns=4 * MS)
            for i in range(1, 13)
        ]
        mixed = row("mixed", 8, [stream(i + 20, range(1, 527, 21), 550) for i in range(8)], calls)
        self.assertEqual((mixed["p99_ms"], mixed["lag_p99_ms"]), (4, 2))
        stops = [
            dict(stream(i, [1, 2, 3], end), closed_ns=4 * MS, exit=reason)
            for i, (end, reason) in enumerate([(21, "completed"), (13, "interrupted")])
        ]
        recovery = [dict(id=i, start_ns=30 * MS, end_ns=MS) for i in (2, 3)]
        cancel = row("cancel", 1, stops, recovery)
        self.assertEqual((cancel["p99_ms"], cancel["max_ms"], cancel["completed"]), (9, 17, 1))
        stops[0]["event_ns"].pop()
        with self.assertRaisesRegex(ValueError, "invalid events"):
            row("cancel", 1, stops, recovery)

    def test_full_stream_counts_and_handler_exit(self):
        rows = [dict(stream(i, [1, 2, 3], 7), closed_ns=4 * MS, exit="cancelled") for i in range(24)]
        calls = [dict(id=i + 24, start_ns=8 * MS, end_ns=MS) for i in range(24)]
        data = dict(case="cancel", clients=1, streams=rows, greetings=calls, peak_kib=123)
        plan = (1, "cancel", 1, "go")
        row = results.summarize("linux", plan, data, False)
        self.assertEqual((row["cancelled"], row["p99_ms"], row["events"]), (24, 3, 72))
        rows.pop()
        with self.assertRaisesRegex(ValueError, "incomplete request set"):
            results.validate(plan, data, False)

    def test_hung_stream_keeps_diagnostics_and_no_success_file(self):
        plan = (1, "paced", 1, "go")
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(subprocess, "Popen") as launch,
            patch.object(matrix.os, "killpg") as terminate,
        ):
            proc = launch.return_value
            proc.poll.return_value = None
            proc.communicate.side_effect = [
                subprocess.TimeoutExpired("driver", 105),
                (b"partial", b"last log"),
            ]
            with self.assertRaisesRegex(ValueError, "timed out"):
                matrix.trial(Path(tmp), plan, True)
            terminate.assert_called_once_with(proc.pid, matrix.signal.SIGTERM)
            self.assertEqual((Path(tmp) / "1-paced-1-go.failed").read_bytes(), b"partial")
            self.assertIn("last log", (Path(tmp) / "1-paced-1-go.stderr").read_text())
            self.assertFalse(list(Path(tmp).glob("*.gz")))
