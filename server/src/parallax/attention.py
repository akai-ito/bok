"""One background worker. Group chat bursts, never replay an interrupted action."""

import asyncio
import json
import re
from uuid import uuid4
from zoneinfo import ZoneInfo

from parallax import (
    agent,
    mailbox,
    memory,
    models,
    monitoring,
    personal,
    setup,
    subscriptions,
    tools,
)
from parallax.models import Provider, Task, routing
from parallax.prompts import BACKGROUND, render
from parallax.prompts import background as prompts
from parallax.store import job_id, stamp

SHADOW_INSTRUCTION = render("background/shadow.md")
QUESTIONS = {
    "attention": {
        "yes": render("background/shadow-yes.md"),
        "no": render("background/shadow-no.md"),
    }
}


async def classify(state):
    async with routing.decision(
        task=Task.SHADOW,
        state={**state, "instruction": SHADOW_INSTRUCTION},
        questions=QUESTIONS,
    ) as answers:
        result = {}
        for key, choices in QUESTIONS.items():
            answer = answers[key]
            if answer["choice"] not in choices or not 0 <= answer["confidence"] <= 1:
                raise models.RejectedResponse()
            result[key] = {"choice": answer["choice"], "confidence": answer["confidence"]}
        return result


def post_update(db, body, files=(), *, push=True):
    with db.db() as conn:
        conn.execute(
            "INSERT OR IGNORE INTO preferences VALUES('updates.thread',?)", (str(uuid4()),)
        )
        tid = conn.execute("SELECT value FROM preferences WHERE key='updates.thread'").fetchone()[0]
    turn = str(uuid4())
    db.begin(turn, tid, "Assistant Updates")
    result = {"status": "complete", "update": True, "files": files}
    db.finish(turn, body, result)
    if push:
        personal.notify(db, result=result | {"preview_turn": turn})


def owner_notes(home, db, kind):
    notes = personal.notes(db).model_dump()
    # This is an editable notebook topic. Read the current revision for every
    # mail turn without putting its contents in the classifier or activity log.
    if kind == "mail" and (home / "memory" / "topics" / "mail.md").is_file():
        notes["mail"] = memory.read(home, memory.key("topics/mail.md"))["body"]
    return notes


def mail_update(answer, original):
    first, _, comment = answer.strip().partition("\n")
    if first.strip() == "QUIET_NOTE":
        return comment.strip(), False
    if first.strip() != "SHOW_ORIGINAL":
        return answer, True
    if not original or not original["meta"].get("complete") or original["meta"].get("truncated"):
        return "I couldn’t verify the full email text. Please open the original in Mail.", True
    # The owner sees the exact decoded message captured before any mailbox
    # changes, even when the model only received a short excerpt.
    text = original["title"] + "\n" + original["body"]
    longest = max((len(run) for run in re.findall(r"`+", text)), default=0)
    fence = "`" * max(3, longest + 1)
    notice = f"{fence}email\n{text}\n{fence}"
    if comment.strip():
        notice += "\n\n" + comment.strip()
    return notice, True


def claim(db):
    with db.db() as c:
        c.execute("BEGIN IMMEDIATE")
        # A short pause combines rapid replies. A continuous chat gets a turn after one minute.
        first = c.execute("""SELECT a.id,a.record,r.kind,json_extract(r.meta,'$.chat') AS chat
            FROM attention a LEFT JOIN records r ON r.id=a.record WHERE a.status='pending'
            AND (r.kind IS NULL OR r.kind!='message' OR julianday(a.created)<=julianday('now','-60 seconds')
            OR NOT EXISTS(SELECT 1 FROM attention b JOIN records s ON b.record=s.id
              WHERE b.status='pending' AND json_extract(s.meta,'$.chat')=json_extract(r.meta,'$.chat')
              AND julianday(b.created)>julianday('now','-12 seconds')))
            ORDER BY a.created,a.rowid LIMIT 1""").fetchone()
        if not first:
            return []
        jobs = [first]
        if first["chat"]:
            jobs = c.execute(
                """SELECT a.id,a.record FROM attention a JOIN records r ON a.record=r.id
              WHERE a.status='pending' AND json_extract(r.meta,'$.chat')=?
              ORDER BY r.date,r.rowid LIMIT 60""",
                (first["chat"],),
            ).fetchall()
        c.executemany(
            "UPDATE attention SET status='working' WHERE id=?", [(j["id"],) for j in jobs]
        )
    return jobs


def excerpt(db, row, limit, parents=None):
    if parents is None:
        parents = tools.reply_parents(db, [row])
    result = tools.brief(row, limit, parents=parents)
    if row["kind"] != "message":
        meta = row["meta"]
        result["speaker"] = (
            "me" if meta.get("outgoing") else meta.get("speaker") or meta.get("sender") or "unknown"
        )
    return result


def context(home, db, rows, zone):
    first = rows[0]
    mail = first["kind"] == "mail"
    meta = first["meta"]
    earlier = []
    info = {}
    original = None
    if mail:
        current = tools.fetch(home, first, full=True)
        if current["meta"].get("isDraft"):
            raise ValueError("Draft")
        if meta.get("provider") and not meta.get("outgoing"):
            original = current
        rows = [current]
        cfg = mailbox.account(home, meta["provider"])
        info["mailbox_changes_enabled"] = cfg.get("allow_changes", False)
        if meta.get("references") and meta.get("messageID"):
            with mailbox.session(home, cfg) as client:
                linked = mailbox.conversation(client, cfg, current, for_model=True)
            earlier = [
                r
                for r in linked
                if r["meta"]["messageID"] != meta["messageID"] and r["date"] <= first["date"]
            ]
            tools.remember(db, earlier)
    else:
        with db.db() as c:
            recent = c.execute(
                """SELECT * FROM records WHERE kind='message' AND source=?
                AND json_extract(meta,'$.chat')=? AND (date,rowid)<(?,(SELECT rowid FROM records WHERE id=?))
                ORDER BY date DESC,rowid DESC LIMIT 32""",
                (first["source"], meta["chat"], first["date"], first["id"]),
            ).fetchall()
        earlier = [db.unpack(r) for r in reversed(recent)]
    parents = tools.reply_parents(db, [*earlier, *rows])
    return {
        "timezone": str(zone),
        **info,
        "earlier": [excerpt(db, r, 36000 // max(1, len(earlier)), parents) for r in earlier],
        "new": [excerpt(db, r, 40000 // len(rows), parents) for r in rows],
    }, original


async def shadow(state):
    try:
        return await classify(state)
    except Exception as exc:  # noqa: BLE001 - preserve per-turn errors without private provider text
        return {"error": type(exc).__name__}


async def step(home, db, zone, *, discoveries_queue=None):
    jobs = claim(db)
    if not jobs:
        return False
    monitoring.begin()
    rows = []
    with db.db() as c:
        valid = []
        for job in jobs:
            row = db.get(job["record"])
            if not row or row["meta"].get("isDraft") or job_id(row) != job["id"]:
                c.execute(
                    "UPDATE attention SET status='superseded',finished=? WHERE id=?",
                    (stamp(), job["id"]),
                )
            else:
                valid.append(job)
                rows.append(row)
    if not valid:
        return True
    turn = valid[0]["id"]
    actor = agent.Assistant(home, db, turn, background=True)
    cfg = actor.settings
    kind = "mail" if rows[0]["kind"] == "mail" else "messaging"
    mode = cfg[kind + "_model"]
    summary = {"model": mode, "count": len(rows), "actions": actor.log}
    status = "error"
    predicted = None
    notice = ""
    push = True
    try:
        state, original = await asyncio.to_thread(context, home, db, rows, zone)
        summary["exchange"] = state
        if not cfg["complete"] or not cfg["background"]:
            status = "paused"
            return True
        if cfg[kind + "_shadow"]:
            predicted = asyncio.create_task(shadow(state))
        notes = await asyncio.to_thread(owner_notes, home, db, kind)
        blocked = (
            kind == "mail"
            and not rows[0]["meta"].get("outgoing")
            and subscriptions.blocked(db, rows[0])
        )
        if blocked and state["mailbox_changes_enabled"]:
            await asyncio.to_thread(
                actor.call,
                "change_mail",
                {"id": rows[0]["id"], "read": True, "destination": "trash"},
            )
        prompt = prompts.review(
            mail=kind == "mail",
            owner_preferences=notes,
            exchange=state,
            blocked_actions=actor.log if blocked else None,
        )
        with db.db() as c:
            c.execute("UPDATE attention SET summary=? WHERE id=?", (json.dumps(summary), turn))
        web_search = mode == Provider.CODEX
        model = routing.selected(
            provider=mode, hosted_model=routing.defaults(db)["mail" if kind == "mail" else "chat"]
        )
        answer = await models.generate(
            task=Task.MAIL_REVIEW if kind == "mail" else Task.MESSAGE_REVIEW,
            model=model,
            base_instructions=BACKGROUND,
            instructions=prompt.instructions,
            input=prompt.input,
            web_search=web_search,
            tools=actor,
            timeout_seconds=20 * 60,
        )
        summary["answer"] = answer
        if answer.strip() != "QUIET":
            notice = answer
            if kind == "mail":
                notice, push = mail_update(answer, original)
        status = "complete"
    except Exception as exc:  # noqa: BLE001 - preserve per-turn errors without private provider text
        monitoring.event("review_error", error=type(exc).__name__)
        summary["error"] = type(exc).__name__
        notice = f"Couldn’t finish reviewing {rows[0]['source']} · {type(exc).__name__}. Check the source before retrying."
    finally:
        if predicted:
            summary["shadow"] = await predicted
        with db.db() as c:
            c.executemany(
                "UPDATE attention SET status=?,summary=?,finished=? WHERE id=?",
                [
                    (status, json.dumps(summary) if job["id"] == turn else None, stamp(), job["id"])
                    for job in valid
                ],
            )
    if (
        status == "complete"
        and discoveries_queue is not None
        and not blocked
        and any(not row["meta"].get("outgoing") for row in rows)
    ):
        # A burst of incoming mail must never stall the main assistant or
        # leave an unbounded backlog of old private thread excerpts in RAM.
        if discoveries_queue.full():
            discoveries_queue.get_nowait()
            discoveries_queue.task_done()
        discoveries_queue.put_nowait(state)
    if notice or actor.files:
        await asyncio.to_thread(post_update, db, notice or "Files ready", actor.files, push=push)
    return True


def recover(db):
    with db.db() as c:
        count = c.execute(
            "UPDATE attention SET status='interrupted',finished=? WHERE status='working'",
            (stamp(),),
        ).rowcount
    if count:
        post_update(
            db, "Background work was interrupted. Check recent activity before repeating changes."
        )


async def work(home, db):
    from . import discoveries, discovery_media, magazine
    from .learning import learn

    if not setup.load(home)["complete"]:
        raise models.ModelError("Finish setup first.")
    recover(db)
    queue = asyncio.Queue(maxsize=16)
    tasks = {
        "learning": asyncio.create_task(learn(home, db)),
        "research": asyncio.create_task(discoveries.worker(home, db, queue)),
        "media": asyncio.create_task(discovery_media.worker(home, db)),
        "editorial": asyncio.create_task(magazine.worker(home, db)),
    }
    for name, task in tasks.items():
        task.add_done_callback(lambda task, name=name: monitoring.finished(name, task))
    observer = asyncio.create_task(monitoring.supervise(db, tasks))
    try:
        while True:
            cfg = setup.load(home)
            if not cfg["complete"]:
                return
            if cfg["background"] and await step(
                home, db, ZoneInfo(cfg["timezone"]), discoveries_queue=queue
            ):
                continue
            await asyncio.sleep(2)
    finally:
        running = (observer, *tasks.values())
        for task in running:
            task.cancel()
        await asyncio.gather(*running, return_exceptions=True)
