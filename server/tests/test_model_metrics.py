"""Only simulated model measurements. Never run a model or access the owner store."""

import asyncio
import json
import os
import subprocess
import sys
from contextvars import ContextVar
from enum import StrEnum
from stat import S_IMODE
from urllib.request import urlopen

import pytest
from prometheus_client import generate_latest
from prometheus_client.parser import text_string_to_metric_families

from parallax import monitoring
from parallax.models import metrics


class Task(StrEnum):
    EXAMPLE = "example"


def sample(metric, **labels):
    return metrics.registry.get_sample_value("bok_model_" + metric, labels)


def test_one_request_two_attempts_count_usage_even_on_rejection(monkeypatch, capsys):
    class Rejected(Exception):
        reason = "repeated_author"

    labels = {"task": "example", "provider": "codex", "model": "sample", "web_search": "true"}
    monkeypatch.setenv("PARALLAX_CODEX_USD_PER_MILLION", "10,2,20")
    monkeypatch.setattr(metrics, "_models", set())
    monkeypatch.setattr(monitoring, "request_id", ContextVar("test", default="operation"))
    with metrics.request(
        task=Task.EXAMPLE, provider="codex", model="sample", web_search=True
    ) as run:
        assert sample("requests_in_progress", task="example") == 1
        with pytest.raises(Rejected), run.attempt() as first:
            first.first_output()
            first.first_output()
            first.usage({"input": 1200, "cached": 100, "output": 180, "private": "redact me"})
            raise Rejected("redact me")
        with run.attempt() as second:
            second.first_output()
            second.usage({"input": 600, "output": 100})
            second.usage({"input": 600, "output": 60})

    assert sample("requests_in_progress", task="example") == 0
    assert sample("requests_total", **labels, outcome="success") == 1
    assert sample("attempts_per_request_sum", **labels, outcome="success") == 2
    assert sample("attempts_total", **labels, outcome="rejected", reason="repeated_author") == 1
    assert sample("attempts_total", **labels, outcome="success", reason="none") == 1
    assert sample("first_token_seconds_count", **labels) == 2
    assert sample("tokens_total", **labels, outcome="success", kind="input") == 1200
    assert sample("tokens_total", **labels, outcome="success", kind="output") == 160
    assert sample("tokens_total", **labels, outcome="rejected", kind="input") == 1200
    assert sample("tokens_total", **labels, outcome="rejected", kind="cached") == 100
    assert sample("estimated_cost_usd_total", **labels, outcome="rejected") == pytest.approx(0.0148)
    logs = capsys.readouterr().err
    assert "redact me" not in logs
    assert b"redact me" not in generate_latest(metrics.registry)
    events = [json.loads(line) for line in logs.splitlines()]
    assert len(events) == 3 and {row["operation"] for row in events} == {"operation"}
    assert len({row["run"] for row in events}) == 1


@pytest.mark.parametrize(
    "error,outcome,reason",
    [
        (TimeoutError, "error", "timeout"),
        (asyncio.CancelledError, "cancelled", "cancelled"),
        (GeneratorExit, "cancelled", "cancelled"),
    ],
)
def test_cancel_or_timeout_releases_request(error, outcome, reason, monkeypatch):
    monkeypatch.setattr(metrics, "_models", set())
    monkeypatch.delenv("PARALLAX_STUDIO_USD_PER_MILLION", raising=False)
    labels = {
        "task": "example",
        "provider": "studio",
        "model": error.__name__,
        "web_search": "false",
    }
    with (
        pytest.raises(error),
        metrics.request(task=Task.EXAMPLE, provider="auto", model=None) as run,
        run.attempt() as attempt,
    ):
        attempt.select(provider="studio", model=error.__name__)
        attempt.usage({"input": 123})
        raise error

    assert sample("requests_in_progress", task="example") == 0
    assert sample("requests_total", **labels, outcome=outcome) == 1
    assert sample("attempts_total", **labels, outcome=outcome, reason=reason) == 1
    assert sample("tokens_total", **labels, outcome=outcome, kind="input") == 123
    assert sample("estimated_cost_usd_total", **labels, outcome=outcome) is None
    assert sample("first_token_seconds_count", **labels) is None


def test_untrusted_values_never_become_labels_or_logs(capsys):
    class Failed(Exception):
        reason = "secret"

    with (
        pytest.raises(Failed),
        metrics.request(task="secret", provider="codex", model="private secret") as run,
        run.attempt(),
    ):
        raise Failed("secret")

    assert "secret" not in capsys.readouterr().err
    assert b"secret" not in generate_latest(metrics.registry)


def test_worker_exposes_only_model_metrics_on_loopback(monkeypatch):
    monkeypatch.delenv("BOK_WORKER_METRICS_PORT", raising=False)
    assert metrics.start_worker() is None
    monkeypatch.setenv("BOK_WORKER_METRICS_PORT", "0")
    server, thread = metrics.start_worker()
    try:
        host, port = server.server_address
        assert host == "127.0.0.1"
        with urlopen(f"http://127.0.0.1:{port}/metrics", timeout=3) as response:
            body = response.read()
        assert b"bok_model_requests_total" in body and b"bok_sync" not in body
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=3)


def test_cli_increments_survive_separate_commands_and_failures(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setattr(metrics, "_models", set())
    data = tmp_path / ".local/share"
    path = data / "bok-monitoring/textfile/models.prom"
    path.parent.mkdir(parents=True)
    home = data / "parallax"

    def execute(store, error=False):
        with (
            metrics.cli_reporting(store),
            metrics.request(task=Task.EXAMPLE, provider="studio", model="cli") as run,
            run.attempt() as attempt,
        ):
            attempt.usage({"input": 75})
            if error:
                raise TimeoutError

    execute(tmp_path)
    assert not path.exists()
    execute(home)
    with pytest.raises(TimeoutError):
        execute(home, error=True)
    execute(home)
    assert S_IMODE(path.stat().st_mode) == 0o644
    text = path.read_text()
    assert "_created" not in text and "_in_progress" not in text
    assert 'model="sample"' not in text
    samples = [s for family in text_string_to_metric_families(text) for s in family.samples]
    assert sum(s.value for s in samples if s.name == "bok_model_requests_total") == 3
    assert sum(s.value for s in samples if s.name == "bok_model_tokens_total") == 225
    assert (
        sum(s.value for s in samples if s.name == "bok_model_attempt_duration_seconds_count") == 3
    )
    assert any(
        s.name == "bok_model_attempts_total" and s.labels["reason"] == "timeout" for s in samples
    )


def test_simultaneous_cli_runs_publish_both_results(tmp_path):
    path = tmp_path / ".local/share/bok-monitoring/textfile/models.prom"
    path.parent.mkdir(parents=True)
    program = """
from enum import StrEnum
from pathlib import Path
from parallax.models import metrics
class Task(StrEnum):
    AUDIT = "audit"
with metrics.cli_reporting(Path.home() / ".local/share/parallax"):
    with metrics.request(task=Task.AUDIT,provider="codex",model="example") as run, run.attempt():
        pass
"""
    processes = [
        subprocess.Popen([sys.executable, "-c", program], env={**os.environ, "HOME": str(tmp_path)})
        for _ in range(2)
    ]
    assert [process.wait(timeout=30) for process in processes] == [0, 0]
    totals = [
        sample.value
        for family in text_string_to_metric_families(path.read_text())
        for sample in family.samples
        if sample.name == "bok_model_requests_total"
    ]
    assert totals == [2]
