import subprocess
import unittest
from unittest.mock import patch

from iphone import needs_build, plan


class IPhoneChecks(unittest.TestCase):
    def test_independent_files(self):
        self.assertFalse(
            needs_build(
                [
                    b"server/src/parallax/api.py",
                    b"server/tests/test_api.py",
                    b"server/uv.lock",
                    b"server/pyproject.toml",
                    b"deploy/release/release.py",
                    b"README.md",
                    b"docs/setup.md",
                ]
            )
        )

    def test_shared_inputs_and_unknown_paths_require_both_checks(self):
        for path in (
            b"ios/App/View.swift",
            b"ios/Logic/Package.swift",
            b".github/workflows/checks.yml",
            b"server/visual-lab/components.json",
            b"server/src-new/file",
            b"unknown",
        ):
            with self.subTest(path=path):
                self.assertTrue(needs_build([b"docs/a", path]))

    @patch("iphone.subprocess.run")
    def test_no_baseline_or_unreadable_diff_builds(self, run):
        self.assertTrue(plan(""))
        run.assert_not_called()
        run.return_value = subprocess.CompletedProcess([], 1, stdout=b"")
        self.assertTrue(plan("a" * 40))

    @patch("iphone.subprocess.run")
    def test_compare_both_sides_of_moves_with_verified_commit(self, run):
        base = "a" * 40
        run.return_value = subprocess.CompletedProcess(
            [], 0, stdout=b"ios/Old.swift\x00docs/new\nname\x00"
        )
        self.assertTrue(plan(base))
        command = run.call_args.args[0]
        self.assertIn("--no-renames", command)
        self.assertEqual(command[-3:], [base, "HEAD", "--"])
