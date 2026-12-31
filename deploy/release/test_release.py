import io
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import release as r

SHA = "1" * 40
ARGS = (SHA, "42", "1")


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        base = Path(directory.name).resolve()
        self.enterContext(
            patch.multiple(
                r,
                ROOT=base / "releases",
                UNITS=base / "units",
                LIVE=base / "live",
                DATA=base / "private",
            )
        )
        r.ROOT.mkdir()
        r.UNITS.mkdir()
        self.previous = r.ROOT / "legacy"
        self.target = r.ROOT / SHA
        for path in (self.previous, self.target):
            (path / "deploy").mkdir(parents=True)
            for name in r.FILES:
                (path / "deploy" / name).write_text(path.name)
        r.point(r.LIVE, self.previous)
        for name in r.FILES:
            (r.UNITS / name).write_text("legacy")
        self.head = self.enterContext(patch.object(r, "main_head", return_value=SHA))
        self.enterContext(patch.object(r, "system", return_value=""))
        self.enterContext(
            patch.object(
                r,
                "running",
                return_value={
                    "parallax.service",
                    "parallax-source@gmail.service",
                    "parallax-models.service",
                },
            )
        )
        self.idle = self.enterContext(patch.object(r, "idle", return_value=True))
        self.enterContext(patch.object(r.time, "sleep"))

    def test_only_tagged_peer_and_exact_request(self):
        conn = Mock()
        conn.getpeername.return_value = ("127.0.0.1", 0)
        valid = (" ".join(ARGS) + "\n").encode()
        with patch.object(r, "run", return_value='{"Node":{}}'):
            self.assertRaises(ValueError, r.request, conn)
        with patch.object(
            r, "run", return_value='{"Node":{"Tags":["tag:bok-deploy"]}}'
        ):
            conn.makefile.side_effect = [
                io.BytesIO(valid),
                io.BytesIO(b"../script 42 1\n"),
            ]
            self.assertEqual(r.request(conn), ARGS)
            self.assertRaises(ValueError, r.request, conn)

    def test_both_checks_required_on_exact_main_push(self):
        event = {
            "head_branch": "main",
            "path": ".github/workflows/checks.yml",
            "event": "push",
            "run_attempt": 1,
            "head_sha": SHA,
            "status": "in_progress",
        }
        jobs = [
            {"head_sha": SHA, "name": name, "conclusion": "success"}
            for name in ("service", "iphone")
        ]

        deploy = {
            "name": "deploy",
            "status": "in_progress",
            "run_attempt": 1,
            "head_sha": SHA,
            "conclusion": None,
        }

        def check():
            with patch.object(
                r.urllib.request,
                "urlopen",
                side_effect=[
                    io.StringIO(json.dumps(event)),
                    io.StringIO(json.dumps({"jobs": [*jobs, deploy]})),
                ],
            ):
                r.verify(*ARGS)

        check()
        for key, val in (
            ("event", "pull_request"),
            ("head_sha", "a" * 40),
            ("run_attempt", 2),
            ("head_branch", "other"),
            ("path", "other"),
            ("status", "completed"),
        ):
            with patch.dict(event, {key: val}):
                self.assertRaises(ValueError, check)
        with patch.dict(deploy, run_attempt=2):
            self.assertRaises(ValueError, check)
        # The Mac jobs can skip. The two release checks themselves must pass.
        for job in jobs:
            for result in ("failure", "skipped", "cancelled", None):
                with self.subTest(job=job["name"], result=result):
                    with patch.dict(job, conclusion=result):
                        self.assertRaises(ValueError, check)

    def test_unrelated_services_untouched(self):
        self.assertEqual(
            r.services(), ["parallax-source@gmail.service", "parallax.service"]
        )

    def test_database_idle_observes_pending_work_and_never_creates_a_store(self):
        r.DATA.mkdir()
        path = r.DATA / "bok.sqlite"
        with self.assertRaises(sqlite3.OperationalError):
            r.database_idle()
        self.assertFalse(path.exists())
        conn = sqlite3.connect(path)
        self.addCleanup(conn.close)
        conn.executescript("""
            CREATE TABLE turns(status TEXT);
            CREATE TABLE attention(status TEXT);
            INSERT INTO turns VALUES('pending');
        """)
        self.assertFalse(r.database_idle())
        conn.executescript("""
            UPDATE turns SET status='complete';
            INSERT INTO attention VALUES('working');
        """)
        self.assertFalse(r.database_idle())
        conn.executescript("UPDATE attention SET status='handled';")
        self.assertTrue(r.database_idle())

    def test_idle_or_head_changed(self):
        self.idle.return_value = False
        self.assertEqual(r.switch(self.target), "busy")
        self.idle.return_value = True
        self.head.return_value = "newer"
        self.assertEqual(r.switch(self.target), "superseded")
        self.assertEqual(r.LIVE.resolve(), self.previous)

    def test_drift_stops_switch(self):
        (r.UNITS / r.FILES[0]).write_text("hand edit")
        self.assertRaises(ValueError, r.switch, self.target)
        self.assertEqual(r.LIVE.resolve(), self.previous)

    def test_restore_on_failure(self):
        with patch.object(r, "healthy", side_effect=[ValueError(), True]):
            self.assertEqual(r.switch(self.target), "rolled-back")
        self.assertEqual(r.LIVE.resolve(), self.previous)
        self.assertTrue(
            all((r.UNITS / name).read_text() == "legacy" for name in r.FILES)
        )

    def test_preserves_live_and_previous(self):
        with patch.object(r, "healthy", return_value=True):
            self.assertEqual(r.switch(self.target), "deployed")
        stale = r.ROOT / ("2" * 40)
        stale.mkdir()
        with patch.object(r, "clean"):
            r.prune()
        self.assertFalse(stale.exists())
        self.assertTrue(self.previous.exists())
        self.assertEqual((r.ROOT / "previous").resolve(), self.previous)
        self.assertEqual(r.LIVE.resolve(), self.target)

    def test_fresh_sync_required(self):
        source = {
            "source": "Gmail Inbox",
            "status": "Synced",
            "last": "2026-01-01T00:00:00+00:00",
        }
        with patch.object(
            r, "api", side_effect=lambda _: json.dumps({"sources": [source]})
        ):
            self.assertTrue(r.healthy(r.services(), 0))
            self.assertFalse(r.healthy(r.services(), 2_000_000_000))
            source["status"] = "Stopped"
            self.assertFalse(r.healthy(r.services(), 0))

    def test_unchanged_skips_install(self):
        other = r.ROOT / ("2" * 40)
        other.mkdir()
        r.point(r.LIVE, other)
        with (
            patch.object(r, "clean"),
            patch.object(r, "inputs", return_value="identical"),
            patch.object(r, "run") as run,
        ):
            self.assertFalse(r.stage(self.target))
            run.assert_not_called()
