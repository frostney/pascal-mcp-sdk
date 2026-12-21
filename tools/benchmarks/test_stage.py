"""Run with Python 3.11+ from any checkout. No network or compilers needed."""

import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import stage


class BenchmarkInputs(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.repo = self.root / "repo"
        self.dest = self.root / "scratch"

        def git(*args):
            return subprocess.check_output(["git", "-C", self.repo, *args], text=True).strip()

        self.repo.mkdir()
        git("init", "-q")
        (self.repo / "source/units").mkdir(parents=True)
        (self.repo / "source/units/test.pas").write_text("archived")
        (self.repo / "lwpt.cfg").write_text("-Fusource/units\n")
        (self.repo / "lwpt.toml").write_text('[package]\nname="pascal-mcp-sdk"\nversion="6.0.0"\n')
        git("add", ".")
        git(
            "-c",
            "user.name=Example",
            "-c",
            "user.email=test@example.org",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "-qm",
            "test release",
        )
        self.commit = git("rev-parse", "HEAD")
        git("-c", "tag.gpgsign=false", "tag", "6.0.0")
        git("-c", "tag.gpgsign=false", "tag", "7.0.0")
        (self.repo / "source/units/test.pas").write_text("local edit")

    def test_freezes_tag_without_checkout(self):
        stage.stage(self.repo, "6.0.0", self.dest, self.commit)
        manifest = json.loads((self.dest / "inputs.json").read_bytes())
        self.assertEqual(manifest["commit"], self.commit)
        self.assertIn("compare/fixtures/snapshot/snapshot_large_3600x2338.png", manifest["files"])
        self.assertFalse(any("__pycache__" in k or k.endswith(".pyc") for k in manifest["files"]))
        self.assertEqual((self.repo / "source/units/test.pas").read_text(), "local edit")
        self.assertEqual((self.dest / "compare/sdk/source/units/test.pas").read_text(), "archived")
        for name, sha in manifest["files"].items():
            self.assertEqual(hashlib.sha256((self.dest / name).read_bytes()).hexdigest(), sha, name)
        with self.assertRaises(ValueError):
            stage.stage(self.repo, "6.0.0", self.dest)
        self.assertEqual(json.loads((self.dest / "inputs.json").read_bytes()), manifest)

    def test_rejects_inconsistent_editions_or_unsafe_destinations(self):
        for version, path, commit in (
            ("main", self.dest, None),
            ("5.9.8", self.dest, None),
            ("7.0.0", self.dest, None),
            ("6.0.0", self.dest, "0" * 40),
            ("6.0.0", self.repo / "build", None),
            ("6.0.0", stage.HERE / "tmp", None),
            ("6.0.0", self.root / "path with spaces", None),
        ):
            with self.subTest(version=version, path=path), self.assertRaises(ValueError):
                stage.stage(self.repo, version, path, commit)
        self.assertFalse(self.dest.exists())

    def test_repeated_suite_reports_recovery_before_starting_servers(self):
        stage.stage(self.repo, "6.0.0", self.dest, self.commit)
        (self.dest / "build.json").write_text("{}")
        for directory, modes in [
            ("stream-full", ["stream", "all"]),
            ("standard", ["standard", "all"]),
            ("stream-smoke", ["smoke"]),
            ("verify", ["verify"]),
        ]:
            prior = self.dest / "results" / directory
            prior.mkdir(parents=True)
            for mode in modes:
                proc = subprocess.run(
                    ["bash", "run.sh", mode], cwd=self.dest, capture_output=True, text=True
                )
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("fresh directory", proc.stderr)
                self.assertNotIn("Traceback", proc.stderr)
                self.assertEqual(list(prior.parent.iterdir()), [prior])
            prior.rmdir()

    def test_invalid_checkout_is_distinct_from_a_missing_tag(self):
        empty = self.root / "empty"
        empty.mkdir()
        for repo in (empty, self.root / "absent"):
            with self.subTest(repo=repo), self.assertRaisesRegex(ValueError, "--repo"):
                stage.stage(repo, "6.0.0", self.dest)
        with self.assertRaisesRegex(ValueError, "git fetch origin tag"):
            stage.stage(self.repo, "6.1.0", self.dest)
        self.assertFalse(self.dest.exists())

    def test_refuses_changed_fixture_and_discards_stage(self):
        original = stage.HERE
        with patch.object(stage, "HERE", self.root / "runner"):
            for pattern in stage.SOURCES:
                for path in original.glob(pattern):
                    if path.is_file():
                        copy = stage.HERE / path.relative_to(original)
                        copy.parent.mkdir(parents=True, exist_ok=True)
                        copy.write_bytes(path.read_bytes())
            source = stage.HERE / "compare/fixtures/generate_fixtures.py"
            source.write_text(source.read_text().replace("0x13572468", "0x13572469"))
            with self.assertRaisesRegex(ValueError, "fixture manifest"):
                stage.stage(self.repo, "6.0.0", self.dest)
            self.assertFalse(self.dest.exists())


if __name__ == "__main__":
    unittest.main()
