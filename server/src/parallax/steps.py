"""Owner-visible descriptions of tool inputs and outcomes. Never expose raw commands."""

import json
import re
from urllib.parse import urlsplit


def command_label(command):
    words = re.findall(r"[a-zA-Z][a-zA-Z0-9_-]*", command if isinstance(command, str) else "")
    programs = {
        "python",
        "python3",
        "curl",
        "wget",
        "git",
        "find",
        "ls",
        "rg",
        "grep",
        "cat",
        "jq",
        "node",
        "head",
        "tail",
        "ffmpeg",
        "sqlite3",
        "pdftotext",
    }
    app = next((w for w in words if w in programs), "Shell")
    hosts = []
    for link in re.findall(r"https?://[^\s'\"<>]+", command if isinstance(command, str) else ""):
        try:
            host = urlsplit(link).hostname
            if host and host not in hosts:
                hosts.append(host)
        except ValueError:
            continue
    return " · ".join([app, *hosts[:3]])


def activity(name, args, result=None, ok=True):
    if not isinstance(args, dict):
        args = {}
    parts = []
    if name == "shell":
        parts.append(command_label(args.get("command")))
    elif name == "search_sources":
        parts.extend(
            [
                args.get("provider") or args.get("source") or "All sources",
                args.get("folder"),
                args.get("query") or "Recent items",
                args.get("start"),
                args.get("end"),
            ]
        )
        if args.get("offset"):
            parts.append("Offset " + str(args["offset"]))
    elif name == "open_item":
        parts.append(
            "Thread"
            if args.get("thread")
            else "Attachment"
            if args.get("part") is not None
            else "Original"
        )
    elif name == "change_mail":
        parts.extend([args.get("destination"), args.get("sender_action")])
        for k in ("read", "flagged"):
            if k in args:
                parts.append(k if args[k] else "un" + k)
    else:
        parts.extend(
            args.get(k) for k in ("action", "query", "provider", "title", "subject", "name")
        )
        if path := args.get("path"):
            parts.append(str(path).split("/")[-1])
        if args.get("page"):
            parts.append("Page " + str(args["page"]))
    desc = " · ".join(str(x)[:120] for x in parts if x)
    event = {"detail": desc[:300]} if desc else {}
    if result is None:
        return event
    try:
        data = json.loads(result)
    except (ValueError, TypeError):
        data = {}
    if not isinstance(data, dict):
        data = {}
    if name == "inspect_file" and data.get("pages"):
        event["detail"] = desc + " of " + str(data["pages"])
    if not ok:
        event["outcome"] = str(data.get("error") or "Failed")[:200]
        event["failed"] = True
    elif "exit" in data:
        event.update(outcome="Exit " + str(data["exit"]), failed=data["exit"] != 0)
    elif isinstance(data.get("items", data.get("pages")), list):
        rows = data.get("items", data.get("pages"))
        event["outcome"] = str(len(rows)) + " returned"
        if name == "search_sources" and rows:
            sources = sorted(
                {row["source"] for row in rows if isinstance(row, dict) and row.get("source")}
            )
            if sources:
                event["outcome"] += " · " + ", ".join(sources)
        if data.get("errors"):
            event["outcome"] += " · " + " · ".join(map(str, data["errors"]))[:180]
    elif data.get("title"):
        event["outcome"] = str(data["title"])[:150]
    else:
        event["outcome"] = "Completed"
    return event
