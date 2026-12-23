import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import release_checks


class ReleaseChecksTest(unittest.TestCase):
    def setUp(self):
        self.run_info = {
            "id": 42, "head_sha": "source", "head_branch": "devel",
            "head_repository": {"full_name": "owner/repo"},
            "event": "push", "path": ".github/workflows/devel.yml",
            "status": "completed", "conclusion": "success",
        }
        self.job = {
            "name": "Desktop and mobile tests", "conclusion": "success",
            "steps": [
                {"name": "Test desktop", "conclusion": "success"},
                {"name": "Analyze and test mobile", "conclusion": "success"},
            ],
        }

    def check(self):
        responses = [
            "base source", "tree\ntree",
            json.dumps({"workflow_runs": [self.run_info]}),
            json.dumps({"jobs": [self.job]}),
        ]
        with patch.object(release_checks, "read", side_effect=responses):
            return release_checks.matching_run("owner/repo", "merge")

    def test_matching_merge(self):
        self.assertEqual(self.check(), 42)

    def test_no_merge_or_changed_tree_never_queries_actions(self):
        for responses in (["base"], ["base source", "new\nold"]):
            with patch.object(release_checks, "read", side_effect=responses):
                self.assertIsNone(release_checks.matching_run("owner/repo", "merge"))

    def test_wrong_source_or_unsuccessful_run(self):
        for field, value in [
            ("head_sha", "other"), ("head_branch", "other"),
            ("head_repository", {"full_name": "fork/repo"}),
            ("event", "pull_request"), ("path", ".github/workflows/other.yml"),
            ("status", "in_progress"), ("conclusion", "failure"),
        ]:
            with self.subTest(field=field), patch.dict(self.run_info, {field: value}):
                self.assertIsNone(self.check())

    def test_missing_or_skipped_steps(self):
        for step in self.job["steps"]:
            with patch.dict(step, conclusion="skipped"):
                self.assertIsNone(self.check())
        self.job["steps"].pop()
        self.assertIsNone(self.check())

    def test_missing_run_or_api_failure_enables_full_checks(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "output"
            env = {"GITHUB_OUTPUT": str(output), "GITHUB_SHA": "merge",
                   "GITHUB_REPOSITORY": "owner/repo"}
            for result in ('{"workflow_runs":[]}', "invalid", subprocess.TimeoutExpired("gh", 15)):
                responses = ["base source", "tree\ntree", result]
                with patch.dict(os.environ, env), patch.object(release_checks, "read", side_effect=responses):
                    release_checks.main()
            self.assertEqual(output.read_text().splitlines(), ["reuse_flutter=false"] * 3)
