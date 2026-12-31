import asyncio
import json

from fastapi.testclient import TestClient
from prometheus_client.parser import text_string_to_metric_families

from parallax import monitoring
from parallax.api import make_app
from parallax.store import Store

OWNER = "x" * 44
SCRAPE = "y" * 44


def test_scrape_key_cannot_read_or_change_owner_data(tmp_path):
    (tmp_path / "metrics.token").write_text(SCRAPE)
    with TestClient(make_app(tmp_path, OWNER)) as client:
        assert client.get("/metrics").status_code == 401
        client.headers["Authorization"] = "Bearer " + SCRAPE
        assert client.get("/metrics").status_code == 200
        for path in ["/v1/usage", "/v1/status", "/v1/threads"]:
            assert client.get(path).status_code == 401
        for path in ["/metrics", "/v1/chat"]:
            assert client.post(path, json={}).status_code == 401
        client.headers["Authorization"] = "Bearer " + OWNER
        assert client.get("/metrics").status_code == 200


def test_paired_cross_process_counters_and_redaction(tmp_path, capsys):
    api = Store(tmp_path)
    worker = Store(tmp_path)
    worker.meter("studio", "success", 15, 12, {"input": 312})
    api.meter("studio", "success", 2, None, {})
    worker.meter("studio", "error", 1, 0.8, {})
    worker.meter("private subject", "success", 0.1, None, {})
    worker.status("Calendar", 1, "Read only")
    worker.stopped("private subject", "private body")
    data = monitoring.metrics(api, 0, 0).decode()
    samples = {
        (s.name, tuple(sorted(s.labels.values()))): s.value
        for m in text_string_to_metric_families(data)
        for s in m.samples
    }
    assert samples["bok_calls_total", ("studio", "success")] == 2
    assert samples["bok_paired_responses_total", ("studio",)] == 1
    assert samples["bok_paired_first_seconds_total", ("studio",)] == 12
    assert samples["bok_paired_finish_seconds_total", ("studio",)] == 15
    assert samples["bok_sync_ready", ("calendar",)] == 1
    assert "private" not in data
    output = capsys.readouterr().err
    assert "private" not in output
    assert json.loads(output.splitlines()[-1])["event"] == "sync_stopped"


async def test_supervisor_sees_a_dead_task_without_dumping_its_error(tmp_path, capsys):
    db = Store(tmp_path)

    async def dies():
        raise RuntimeError("private exception")

    failed = asyncio.create_task(dies())
    running = asyncio.create_task(asyncio.sleep(20))
    try:
        await asyncio.gather(failed, return_exceptions=True)
        monitoring.finished("media", failed)
        # An upgraded store may retain a last heartbeat for the retired practice worker.
        monitoring.heartbeat(db, {"media": failed, "research": running, "practice": running})
        report = monitoring.metrics(db, 0, 0).decode()
        assert 'worker="practice"' not in report
        assert 'bok_worker_running{worker="media"} 0.0' in report
        assert 'bok_worker_running{worker="research"} 1.0' in report
        line = capsys.readouterr().err
        assert "RuntimeError" in line and "private" not in line
    finally:
        running.cancel()
        await asyncio.gather(running, return_exceptions=True)


def test_request_ids_link_safe_logs_without_logging_the_question(tmp_path, capsys):
    async def runner(*args, **kwargs):
        yield {"type": "delta", "text": "sensitive answer"}

    with TestClient(
        make_app(tmp_path, OWNER, runner=runner), headers={"Authorization": "Bearer " + OWNER}
    ) as client:
        reply = client.post("/v1/chat", json={"question": "sensitive question"})
        assert reply.status_code == 200
        events = capsys.readouterr().err
        assert "sensitive" not in events
        assert any(
            json.loads(line).get("operation") == reply.headers["X-Request-ID"]
            for line in events.splitlines()
        )


def test_shell_event_omits_command_and_output(capsys):
    from parallax.engine import public_event

    public_event(
        "item/completed",
        {
            "item": {
                "type": "commandExecution",
                "command": "private argument",
                "aggregatedOutput": "private output",
                "exitCode": 7,
            }
        },
    )
    log = capsys.readouterr().err
    assert "private" not in log
    assert json.loads(log)["exit_code"] == 7
