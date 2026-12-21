"""Check the release/host identity of exports without timing a server."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import summaries


class ExportIdentity(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.dest = self.root / "csv"
        for platform, (host, arch) in summaries.PLATFORMS.items():
            folder = self.root / platform / "results"
            folder.mkdir(parents=True)
            files = {
                name: summaries.digest(summaries.HERE / name)
                for name in (
                    "stream/results.py",
                    "stream/matrix.py",
                    "export.py",
                    "compare/commands/plan.py",
                    "compare/commands/run_matrix.py",
                )
            }
            inputs = folder / "inputs.json"
            inputs.write_text(json.dumps({"release": "6.0.0", "commit": "c" * 40, "files": files}))
            build = dict(host=host, arch=arch, inputs=summaries.digest(inputs), node="v26.13.0")
            (folder / "build.json").write_text(json.dumps(build))
        self.mac = self.root / "macos/results"
        self.linux = self.root / "linux/results"

    def test_single_host_full_results_have_distinct_names(self):
        with patch.object(summaries, "streams", return_value=[{"run": 1}]):
            summaries.combine(None, self.linux, "stream", self.dest)
            output = self.dest / "6.0.0-linux-streaming.csv"
            self.assertEqual(output.read_text(), "run\n1\n")
            with self.assertRaises(ValueError):
                summaries.combine(None, self.linux, "stream", self.dest)
            self.assertEqual(output.read_text(), "run\n1\n")

    def test_paired_export_retains_website_filename(self):
        with patch.object(summaries, "streams", return_value=[{"run": 1}]):
            summaries.combine(self.mac, self.linux, "stream", self.dest)
            self.assertEqual((self.dest / "6.0.0-streaming.csv").read_text(), "run\n1\n1\n")

    def test_omitted_swapped_and_modified_inputs_do_not_publish(self):
        for mac, linux in [(None, None), (self.linux, self.mac)]:
            with self.assertRaises(ValueError):
                summaries.combine(mac, linux, "smoke", self.dest)
        (self.mac / "inputs.json").write_bytes((self.mac / "inputs.json").read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "Mismatched build"):
            summaries.combine(self.mac, None, "smoke", self.dest)
        self.assertFalse(self.dest.exists())

    def test_mixed_release_fails_even_when_each_hash_matches(self):
        inputs = self.mac / "inputs.json"
        inputs.write_text(inputs.read_text().replace("6.0.0", "7.0.0"))
        path = self.mac / "build.json"
        build = json.loads(path.read_bytes())
        build["inputs"] = summaries.digest(inputs)
        path.write_text(json.dumps(build))
        with self.assertRaisesRegex(ValueError, "Different SDK"):
            summaries.combine(self.mac, self.linux, "stream", self.dest)
        self.assertFalse(self.dest.exists())

    def test_verify_files_are_required_and_each_check_must_pass(self):
        folder = self.linux / "smoke/raw"
        folder.mkdir(parents=True)
        targets = summaries.standard.labels
        proof = {
            "driver_assertions": 444,
            "targets": {
                name: {transport: {"requests": 51} for transport in ("stdio", "http")}
                for name in targets
            },
        }
        (folder / "contracts.json").write_text(json.dumps(proof))
        data = {
            "mode": "verify",
            "passed": 74,
            "failed": 0,
            "checks": [{"name": str(n), "pass": True} for n in range(74)],
            "observations": [
                {"transport": t, "id": n} for t in ("stdio", "http") for n in range(1, 52)
            ],
        }
        for name in targets:
            path = folder / f"verify_{name}.json"
            path.write_text(json.dumps(data))
        summaries.check_verification(folder)
        data["checks"][0]["pass"] = False
        path.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, "Failed driver"):
            summaries.check_verification(folder)
        path.unlink()
        with self.assertRaisesRegex(FileNotFoundError, "verify_"):
            summaries.check_verification(folder)

    def test_explicit_stage_is_checked_for_every_suite(self):
        for suite in ("smoke", "stream", "all", "standard"):
            with self.subTest(suite=suite), self.assertRaisesRegex(ValueError, "--stage"):
                summaries.combine(None, self.linux, suite, self.dest, self.root)
        self.assertFalse(self.dest.exists())

    def test_moved_results_explain_missing_stage(self):
        run = subprocess.run(
            [sys.executable, "-B", summaries.__file__, "--linux", self.linux, "--into", self.dest],
            text=True,
            capture_output=True,
        )
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("--stage", run.stderr)
        self.assertNotIn("Traceback", run.stderr)
        self.assertFalse(self.dest.exists())
