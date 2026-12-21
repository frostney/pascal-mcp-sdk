"""Fast checks for the Pascal runner, independent of the installed compiler."""

import contextlib
import io
import subprocess
import sys
import tempfile
import unittest

import quick_pascal as runner


class QuickMeasurements(unittest.TestCase):
    def test_missing_tag_explains_how_to_fetch_it(self):
        with tempfile.TemporaryDirectory() as repo:
            subprocess.run(["git", "init", "-q", repo], check=True)
            run = subprocess.run(
                [
                    sys.executable,
                    "-B",
                    runner.__file__,
                    "--repo",
                    repo,
                    "--fpc",
                    sys.executable,
                    "--version",
                    "6.0.0",
                ],
                capture_output=True,
                text=True,
            )
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("git fetch origin tag 6.0.0", run.stderr)
        self.assertNotIn("Traceback", run.stderr)

    def test_preserves_raw_order_and_uses_observed_percentiles(self):
        samples = [n * 1_000_000 for n in range(20, 0, -1)]
        results = {}
        with contextlib.redirect_stdout(io.StringIO()):
            runner.stats("Greeting", samples, results)
        self.assertEqual(results["Greeting"]["samples_ns"][0], 20_000_000)
        self.assertEqual(results["Greeting"]["p50_ms"], 10)
        self.assertEqual(results["Greeting"]["p95_ms"], 19)

    def test_rejects_response_mismatches_and_tool_failures(self):
        for message in (
            {"jsonrpc": "2.0", "id": 3, "result": {}},
            {"jsonrpc": "2.0", "id": 2, "result": {"isError": True}},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32603}},
            {"jsonrpc": "2.0", "id": 2, "result": {}, "error": {"code": -32603}},
        ):
            with self.subTest(message=message), self.assertRaises(ValueError):
                runner.reply(2, message)
        data = {"content": [{"type": "text", "text": "Hello, Ada!"}]}
        self.assertEqual(runner.reply(2, {"jsonrpc": "2.0", "id": 2, "result": data}), data)
