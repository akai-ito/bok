"""Build the four provisioned Grafana dashboards from compact, reviewable definitions."""

import json
from pathlib import Path

SOURCE = {"type": "prometheus", "uid": "bok-linux"}
PAGES = {
    "overview": "Overview",
    "intelligence": "Intelligence",
    "background": "Background",
    "machine": "Linux",
}
HEALTH = [(None, "red"), (1, "green")]
ZERO = [(None, "green"), (1, "red")]


def panel(
    title,
    query,
    unit="short",
    *,
    legend="",
    size=(12, 8),
    kind="timeseries",
    limits=None,
    note="",
):
    queries = [(query, legend)] if isinstance(query, str) else query
    fields = {"unit": unit, "noValue": "No samples"}
    options = {
        "legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
        "tooltip": {"mode": "multi", "sort": "desc"},
    }
    if kind == "stat":
        options = {
            "colorMode": "value",
            "graphMode": "none",
            "textMode": "auto",
            "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
        }
    if limits:
        fields.update(
            color={"mode": "thresholds"},
            thresholds={
                "mode": "absolute",
                "steps": [{"value": value, "color": color} for value, color in limits],
            },
        )
    return {
        "type": kind,
        "title": title,
        "description": note,
        "datasource": SOURCE,
        "gridPos": {"w": size[0], "h": size[1]},
        "options": options,
        "fieldConfig": {"defaults": fields, "overrides": []},
        "targets": [
            {
                "expr": expr,
                "refId": chr(65 + i),
                "legendFormat": label,
                "datasource": SOURCE,
                "instant": kind == "stat",
                "range": kind != "stat",
            }
            for i, (expr, label) in enumerate(queries)
        ],
    }


def stat(title, query, unit="short", limits=None, **kwargs):
    return panel(title, query, unit, kind="stat", size=(6, 4), limits=limits, **kwargs)


def share(field):
    return f"sum by (engine) (increase(bok_paired_{field}_total[1h])) / sum by (engine) (increase(bok_paired_responses_total[1h]))"


def dashboards():
    cpu = '100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m])))'
    memory = "100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)"
    fresh = "(bok_sync_ready == 1) and (time() - bok_sync_timestamp_seconds < 600)"
    stages = "sum by(stage)(increase(bok_codex_stage_seconds_sum[1h])) / sum by(stage)(increase(bok_codex_stage_seconds_count[1h]))"
    calls = "sum by(engine) (bok_calls_total)"
    errors = 'sum by(engine) (bok_calls_total{outcome="error"})'
    paired = "Successful calls with both timings, averaged over the preceding hour. Empty until new calls complete."
    storage = 'node_filesystem_avail_bytes{mountpoint="/home"}'
    pages = {
        "overview": [
            stat("Bok API", 'up{job="bok"}', limits=HEALTH),
            stat(
                "Fresh sources",
                f"count({fresh}) or vector(0)",
                note="Normal status and a successful sync within ten minutes.",
            ),
            stat("Chats and calls", "parallax_active_chats"),
            stat("Pending reviews", 'parallax_attention{state="pending"}'),
            panel(
                "Time since last sync",
                "time() - bok_sync_timestamp_seconds",
                "s",
                legend="{{source}}",
            ),
            panel(
                "Model calls · cumulative",
                calls,
                legend="{{engine}}",
                note="Recorded calls across the API and background workers. Includes usage before monitoring was installed.",
            ),
            panel(
                "Response time · hourly mean",
                [
                    (share("first_seconds"), "{{engine}} · first"),
                    (share("finish_seconds"), "{{engine}} · complete"),
                ],
                "s",
                note=paired,
            ),
            panel("Linux utilisation", [(cpu, "CPU"), (memory, "Memory")], "percent"),
        ],
        "intelligence": [
            panel(
                "Recorded calls by outcome",
                "sum by(engine,outcome)(bok_calls_total)",
                legend="{{engine}} · {{outcome}}",
            ),
            panel(
                "Reported token totals",
                "sum by(kind)(bok_tokens_total)",
                legend="{{kind}}",
                note="Cached tokens can be included in the input count.",
            ),
            panel(
                "First output · hourly mean",
                share("first_seconds"),
                "s",
                legend="{{engine}}",
                note=paired,
            ),
            panel(
                "Completion · hourly mean",
                share("finish_seconds"),
                "s",
                legend="{{engine}}",
                note=paired,
            ),
            panel(
                "Codex stages · hourly mean",
                stages,
                "s",
                legend="{{stage}}",
                note="API process only. First text measures the wait after turn submission and may include tool use.",
            ),
            panel("Recorded errors · cumulative", errors, legend="{{engine}}"),
        ],
        "background": [
            stat("Stopped entries", "parallax_stopped_sources", limits=ZERO),
            stat("In review", 'parallax_attention{state="working"}'),
            stat("API tasks", "parallax_background_tasks"),
            stat(
                "Worker check age",
                "time() - min(bok_worker_timestamp_seconds)",
                "s",
                limits=[(None, "green"), (90, "red")],
            ),
            panel(
                "Sync age by source",
                "time() - bok_sync_timestamp_seconds",
                "s",
                legend="{{source}}",
            ),
            panel("Source ready · 1 means yes", "bok_sync_ready", legend="{{source}}"),
            panel(
                "Review queue and outcomes",
                "parallax_attention",
                legend="{{state}}",
                note="Error and interrupted are retained records, not new incidents.",
            ),
            panel(
                "Worker alive · 1 means yes",
                "bok_worker_running and (time() - bok_worker_timestamp_seconds < 90)",
                legend="{{worker}}",
                note="Task exists and its supervisor checked in. This does not verify the rate of progress.",
            ),
        ],
        "machine": [
            stat("Linux exporter", 'up{job="linux"}', limits=HEALTH),
            stat("Uptime", "time() - node_boot_time_seconds", "s"),
            stat("Home free", storage, "bytes"),
            stat("System free", 'node_filesystem_avail_bytes{mountpoint="/"}', "bytes"),
            panel("CPU · five-minute mean", cpu, "percent", legend="CPU"),
            panel("Memory", memory, "percent", legend="Memory used"),
            panel(
                "Available space",
                "node_filesystem_avail_bytes",
                "bytes",
                legend="{{mountpoint}}",
            ),
            panel(
                "Network · five-minute mean",
                [
                    (
                        f'sum(rate(node_network_{key}_bytes_total{{device!~"lo|veth.*|docker.*|br-.*|tailscale.*"}}[5m]))',
                        label,
                    )
                    for key, label in (("receive", "Received"), ("transmit", "Sent"))
                ],
                "Bps",
            ),
        ],
    }
    for slug, panels in pages.items():
        x = y = 0
        for i, panel_data in enumerate(panels, 1):
            panel_data["id"] = i
            pos = panel_data["gridPos"]
            pos.update(x=x, y=y)
            x += pos["w"]
            if x == 24:
                x = 0
                y += pos["h"]
        yield (
            slug,
            {
                "uid": "bok-" + slug,
                "title": "Bok · " + PAGES[slug],
                "schemaVersion": 39,
                "tags": ["bok"],
                "time": {"from": "now-6h", "to": "now"},
                "timezone": "browser",
                "refresh": "30s",
                "editable": False,
                "panels": panels,
                "links": [
                    {
                        "type": "link",
                        "title": label,
                        "url": "/d/bok-" + key,
                        "keepTime": True,
                        "targetBlank": False,
                        "icon": "dashboard",
                    }
                    for key, label in PAGES.items()
                    if key != slug
                ],
            },
        )


if __name__ == "__main__":
    dest = Path(__file__).parent / "dashboards"
    dest.mkdir(exist_ok=True)
    for name, document in dashboards():
        tmp = dest / (name + ".new")
        tmp.write_text(json.dumps(document))
        tmp.replace(dest / (name + ".json"))
