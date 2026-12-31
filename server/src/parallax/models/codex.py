"""Translate public response events only. No reasoning text or raw tool arguments."""

import asyncio
import json
import os
import re
import tempfile
import time
from collections.abc import AsyncIterator
from contextlib import aclosing, asynccontextmanager, suppress
from urllib.parse import urlsplit

from parallax import monitoring
from parallax.prompts import sections
from parallax.steps import activity

from . import studio
from .errors import ModelError, ModelUnavailable
from .tool_limits import ToolLimits


def public_link(url, title=""):
    if not isinstance(url, str) or len(url) > 2048 or any(c.isspace() or c in "\\<>" for c in url):
        return None
    try:
        parts = urlsplit(url)
        if (
            parts.scheme not in ("https", "http")
            or not parts.hostname
            or parts.username is not None
        ):
            return None
        return {
            "url": url,
            "title": (title.strip() if isinstance(title, str) else "")[:180] or parts.hostname,
        }
    except ValueError:
        return None


def web_details(item):
    action = item.get("action") or {}
    if not isinstance(action, dict):
        return {}
    kind = action.get("type")
    details = {}
    if kind in ("search", "openPage", "findInPage"):
        details["action"] = kind
    if kind == "search" or not kind:
        queries = action.get("queries")
        if not queries:
            queries = [action.get("query") or item.get("query")]
        if isinstance(queries, list):
            details["queries"] = list(
                dict.fromkeys(
                    q.strip()[:512] for q in queries[:12] if isinstance(q, str) and q.strip()
                )
            )
    links = {}
    if kind in ("openPage", "findInPage") and (page := public_link(action.get("url"))):
        links[page["url"]] = page
        if kind == "findInPage" and isinstance(action.get("pattern"), str):
            details["pattern"] = action["pattern"][:180]

    def collect(values, depth=0):
        if not isinstance(values, list) or depth > 2:
            return
        for row in values[:16]:
            if not isinstance(row, dict) or len(links) >= 12:
                continue
            if link := public_link(row.get("url"), row.get("title")):
                links[link["url"]] = link
            collect(row.get("results"), depth + 1)

    collect(item.get("results"))
    if links:
        details["links"] = list(links.values())
    return details


def citations(text):
    # A photo's alt text is not a supporting source. Its linked credit can be one.
    text = re.sub(r"(?ms)^ *(\x60{3}|~{3}).*?(?:^ *\1[ \t]*$|\Z)", "", text)
    text = re.sub(r"\x60[^\x60\n]*\x60", "", text)
    links = {}
    for title, url in re.findall(
        r"(?<!!)\[([^\]\n]{1,180})\]\((https?://[^\s()]+(?:\([^\s()]*\)[^\s()]*)*)\)", text
    ):
        if link := public_link(url, title):
            links.setdefault(url, link)
        if len(links) >= 20:
            break
    return list(links.values())


def public_event(method, data):
    if method == "thread/name/updated" and (name := data.get("threadName")) and name.strip():
        return {"type": "title", "label": name.strip()[:120]}
    if method == "item/agentMessage/delta":
        return {"type": "delta", "text": data["delta"]}
    if method in ("item/started", "item/completed"):
        item = data.get("item", {})
        labels = {
            "webSearch": "Web search",
            "mcpToolCall": "Connected tool",
            "dynamicToolCall": "Tool",
            "imageGeneration": "Image",
            "fileChange": "File change",
            "commandExecution": "Command",
        }
        label = labels.get(item.get("type"))
        if item.get("type") == "dynamicToolCall" and item.get("tool"):
            label = item["tool"].replace("_", " ").capitalize()
        if label:
            extra = {}
            if item["type"] == "commandExecution":
                if method == "item/completed":
                    exit_code = item.get("exitCode")
                    monitoring.event(
                        "command", exit_code=exit_code if type(exit_code) is int else None
                    )
                extra.update(activity("shell", {"command": item.get("command")}))
                if item.get("exitCode") is not None:
                    extra.update(
                        outcome="Exit " + str(item["exitCode"]), failed=item["exitCode"] != 0
                    )
            if item["type"] == "dynamicToolCall":
                extra = activity(item.get("tool"), item.get("arguments"))
            return {
                **extra,
                "type": "tool",
                "label": label,
                "ref": item.get("id", ""),
                "state": "started" if method == "item/started" else "finished",
                **(
                    web_details(item)
                    if item.get("type") == "webSearch"
                    and (
                        method == "item/completed"
                        or (isinstance(item.get("action"), dict) and item.get("action"))
                    )
                    else {}
                ),
            }
    if method == "thread/tokenUsage/updated":
        usage = data.get("tokenUsage", {}).get("last", {})
        return {
            "type": "usage",
            "input": usage.get("inputTokens", 0),
            "output": usage.get("outputTokens", 0),
            "cached": usage.get("cachedInputTokens", 0),
        }
    return None


class VisibleMessages:
    """Keep work updates out of user answers, mail drafts and structured output."""

    def __init__(self):
        self.commentary = {}

    def read(self, method, params):
        item = params.get("item", {})
        if item.get("type") == "agentMessage" and item.get("phase") == "commentary":
            ref = item["id"]
            if method == "item/started":
                self.commentary[ref] = ""
                return {"type": "tool", "label": "Working", "ref": ref, "state": "started"}
            if method == "item/completed":
                progress = self.commentary.pop(ref, "")
                return {
                    "type": "tool",
                    "label": "Progress",
                    "ref": ref,
                    "state": "finished",
                    "detail": (item.get("text") or progress).strip()[:420],
                }
        if method == "item/agentMessage/delta" and params.get("itemId") in self.commentary:
            ref = params["itemId"]
            previous = self.commentary[ref]
            current = (previous + (params.get("delta") or ""))[:420]
            self.commentary[ref] = current
            # Stream only public updates, under the same Activity row. Avoid a
            # separate network frame and view layout for each generated token.
            if len(current) // 24 > len(previous) // 24:
                return {
                    "type": "tool",
                    "label": "Progress",
                    "ref": ref,
                    "state": "started",
                    "detail": current.strip(),
                }
            return None
        return public_event(method, params)


def codex_error(error):
    # Codex diagnostics can include user text. Only expose known, structured causes.
    info = (error or {}).get("codexErrorInfo")
    if isinstance(info, dict):
        info = next(iter(info), "")
    labels = {
        "usageLimitExceeded": "Codex usage limit reached. Check your plan’s reset time.",
        "rateLimitExceeded": "Codex is receiving too many requests. Try again shortly.",
        "serverOverloaded": "Codex is busy. Try again shortly.",
        "contextWindowExceeded": "This conversation is too long. Start a new chat.",
        "unauthorized": "Codex needs a new sign-in on the server.",
        "modelNotFound": "This model is unavailable. Check the model picker.",
        "responseStreamDisconnected": "Codex disconnected before finishing the answer.",
        "responseStreamConnectionFailed": "The server couldn’t start the Codex stream.",
        "httpConnectionFailed": "The server couldn’t connect to Codex.",
        "responseTooManyFailedAttempts": "Codex couldn’t reconnect to finish this answer.",
    }
    return ModelError(labels.get(info, "Codex couldn’t complete this request."))


@asynccontextmanager
async def app_server(*, workspace=None, local=False):
    """One ephemeral Codex session. No account details leave the host."""
    allowed = ("PATH", "HOME", "USER", "SHELL", "LANG", "TMPDIR", "CODEX_HOME", "SSL_CERT_FILE")
    env = {k: os.environ[k] for k in allowed if k in os.environ}
    with tempfile.TemporaryDirectory(prefix="px-chat-") as root:
        binary = os.environ.get("PARALLAX_CODEX", "codex")
        command = [binary]
        if local:
            studio.configure(root, env)
        if workspace:
            root = str(workspace.resolve())
        proc = await asyncio.create_subprocess_exec(
            *command,
            "app-server",
            "--listen",
            "stdio://",
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
            env=env,
            cwd=root,
            limit=4 * 1024 * 1024,
        )

        async def send(message):
            proc.stdin.write(json.dumps(message).encode() + b"\n")
            await proc.stdin.drain()

        async def events():
            while line := await proc.stdout.readline():
                envelope = json.loads(line)
                if (
                    "id" in envelope
                    and "method" in envelope
                    and envelope["method"] != "item/tool/call"
                ):
                    await send(
                        {
                            "id": envelope["id"],
                            "error": {"code": -32601, "message": "Action unavailable"},
                        }
                    )
                    continue
                if "error" in envelope and not str(envelope.get("id", "")).startswith(
                    ("steer-", "live-text-")
                ):
                    raise ModelError(
                        "Codex declined the request. Check account and model settings."
                    )
                yield envelope
            raise ModelError("Codex ended the connection early.")

        async def rpc(num, method, params):
            await send({"id": num, "method": method, "params": params})
            async for item in events():
                if item.get("id") == num:
                    return item["result"]

        try:
            async with asyncio.timeout(1200):
                await rpc(
                    1,
                    "initialize",
                    {
                        "clientInfo": {"name": "parallax", "version": "0.1.0"},
                        "capabilities": {"experimentalApi": True, "requestAttestation": False},
                    },
                )
                await send({"method": "initialized"})
                yield root, rpc, send, events
        finally:
            proc.stdin.close()
            if proc.returncode is None:
                with suppress(ProcessLookupError):
                    proc.terminate()
                try:
                    await asyncio.wait_for(proc.wait(), 4)
                except TimeoutError:
                    with suppress(ProcessLookupError):
                        proc.kill()
                    await proc.wait()


async def catalogue(rpc):
    cursor = None
    models = []
    while True:
        result = await rpc(
            10, "model/list", {"cursor": cursor, "includeHidden": False, "limit": 100}
        )
        for option in result["data"]:
            if option["hidden"] or "text" not in option["inputModalities"]:
                continue
            models.append(
                {
                    "id": option["model"],
                    "name": re.sub(r"(?<=\d)-(?=[A-Za-z])", " ", option["displayName"]),
                    "efforts": [e["reasoningEffort"] for e in option["supportedReasoningEfforts"]],
                    "standard": option["defaultReasoningEffort"],
                }
            )
        cursor = result.get("nextCursor")
        if not cursor:
            break
    if not models:
        raise ModelError("No text models are available for the current Codex account.")
    return models


async def available_models():
    async with asyncio.timeout(10), app_server() as (_, rpc, _, _):
        return await catalogue(rpc)


async def turn_events(
    stream, tid, assistant, *, bind_tool=None, lookup=None, limits=None, steering=None
):
    """Keep reading Codex while tools run. One event loop owns RPC and activity order."""
    waiting = []
    running = {}
    receiving = None

    def mailbox(request):
        # One broad search already fans out across providers and IMAP folders.
        args = request["params"]["arguments"]
        source = args.get("source", "all") if isinstance(args, dict) else None
        selected = source if isinstance(source, list) else [source]
        return any(item in ("all", "mail") for item in selected)

    def ready():
        if not running:
            return waiting.pop(0)
        # Only adjacent searches can overlap. Even open_item can export files.
        # Searches use independent DB transactions for locators and audit rows.
        if any(req["params"]["tool"] != "search_sources" for req in running.values()):
            return None
        reading_mail = any(mailbox(req) for req in running.values())
        for index, req in enumerate(waiting):
            if req["params"]["tool"] != "search_sources":
                break
            if not reading_mail or not mailbox(req):
                return waiting.pop(index)
        return None

    try:
        while True:
            while waiting and len(running) < 3 and (request := ready()):
                params = request["params"]
                name, args = params["tool"], params["arguments"]
                if limits and steering and request["revision"] != len(steering.items):
                    yield request, ('{"error":"Cancelled by a correction."}', None, False)
                    continue
                if limits and not limits.allow(name, args):
                    yield request, limits.stopped_result()
                    continue
                yield request, None
                if lookup and name == "web_search":
                    ref = params.get("callId") or params.get("itemId") or str(request["id"])
                    request["lookup"] = lookup.events(args, ref)
                    call = anext(request["lookup"])
                elif bind_tool:
                    call = request["run_tool"]()
                else:
                    call = asyncio.to_thread(assistant.call, params["tool"], params["arguments"])
                running[asyncio.create_task(call)] = request
            if receiving is None:
                receiving = asyncio.create_task(anext(stream, None))
            done, _ = await asyncio.wait((*running, receiving), return_when=asyncio.FIRST_COMPLETED)
            if receiving in done:
                event = receiving.result()
                receiving = None
                if event is None:
                    return
                params = event.get("params") or {}
                if (
                    assistant
                    and event.get("method") == "item/tool/call"
                    and params.get("threadId", tid) == tid
                ):
                    # Voice may advance to a new question while a tool is queued.
                    if bind_tool:
                        event = dict(event, run_tool=bind_tool(event))
                    if limits and steering:
                        event["revision"] = len(steering.items)
                    waiting.append(event)
                else:
                    yield event, None
            for task in done:
                if task in running:
                    request = running.pop(task)
                    if task.exception() is not None:
                        # Unexpected failures (e.g. the audit write) must not repeat
                        # a possibly completed action or expose a raw DB diagnostic.
                        raise ModelError("Couldn’t finish recording the tool result.")
                    result = task.result()
                    if steps := request.get("lookup"):
                        if result["type"] != "lookup_result":
                            running[asyncio.create_task(anext(steps))] = request
                            yield None, result
                            continue
                        await steps.aclose()
                        result = result["content"], None, result["ok"]
                    if limits:
                        params = request["params"]
                        limits.record(params["tool"], params["arguments"], result)
                    yield request, result
    finally:
        # Running synchronous providers may finish their local audit. Never start
        # queued operations or deliver a late reply after a stopped turn.
        tasks = list(running)
        if receiving is not None:
            tasks.append(receiving)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        for request in running.values():
            if steps := request.get("lookup"):
                await steps.aclose()


def thread_options(
    root,
    model,
    assistant,
    *,
    search=False,
    shell=False,
    instructions=None,
    base_instructions=None,
    lookup=None,
):
    instructions = sections(
        instructions,
        assistant.instructions() if assistant else None,
        lookup.instructions if lookup else None,
    )
    options = {
        "ephemeral": True,
        "approvalPolicy": "never",
        "sandbox": "danger-full-access" if shell else "read-only",
        "cwd": root,
        **({"baseInstructions": base_instructions} if base_instructions else {}),
        **({"developerInstructions": instructions} if instructions else {}),
        "config": {
            "web_search": "live" if search else "disabled",
            "features.shell_tool": shell,
            "features.apps": False,
            "features.multi_agent": False,
            # Bok supplies the tool catalogue, including permission-checked image reads.
            "features.view_image": False,
            "features.goals": False,
            "features.plugins": False,
            "features.hooks": False,
            "mcp_servers": {},
        },
    }
    if assistant:
        tools = list(assistant.catalog())
        if lookup:
            tools.append(lookup.tool())
        options["dynamicTools"] = [
            {
                "type": "function",
                "name": tool["name"],
                "description": tool["description"],
                "inputSchema": tool["parameters"],
            }
            for tool in tools
        ]
    options["model"] = model
    return options


async def stream(
    input: str,
    model: str,
    *,
    search=False,
    local=False,
    lookup=None,
    effort=None,
    assistant=None,
    steering=None,
    instructions=None,
    base_instructions=None,
    schema=None,
) -> AsyncIterator[dict]:
    stage_start = time.monotonic()
    shell = bool(assistant and assistant.full)
    if (local and search) or (lookup and not local):
        raise ModelError("Incompatible search provider.")
    provider = studio.PROVIDER if local else "openai"
    limits = ToolLimits() if local and assistant else None
    async with app_server(workspace=assistant.workspace if shell else None, local=local) as (
        root,
        rpc,
        send,
        events,
    ):
        details = {}
        stage_start = monitoring.stage("initialize", stage_start)
        choices = [await studio.studio_model()] if local else await catalogue(rpc)
        stage_start = monitoring.stage("catalogue", stage_start)
        choice = next((item for item in choices if item["id"] == model), None)
        if choice is None:
            raise ModelUnavailable("The selected model is unavailable. Check Models.")
        if effort is not None and effort not in choice["efforts"]:
            raise ModelError("That reasoning effort is unavailable for this model.")
        options = thread_options(
            root,
            model,
            assistant,
            search=search,
            shell=shell,
            instructions=instructions,
            base_instructions=base_instructions,
            lookup=lookup,
        )
        options["modelProvider"] = provider
        thread = await rpc(2, "thread/start", options)
        monitoring.stage("thread", stage_start)
        if thread.get("modelProvider") != provider or thread.get("model") != model:
            raise ModelError(
                "Codex did not select the requested provider and model. The request stopped."
            )
        effort = effort or choice["standard"]
        if local:
            effort = studio.reasoning(effort)
        tid = thread["thread"]["id"]
        yield {"type": "model", "label": thread["model"]}
        await send(
            {
                "id": 3,
                "method": "turn/start",
                "params": {
                    "threadId": tid,
                    **({"sandboxPolicy": {"type": "dangerFullAccess"}} if shell else {}),
                    "effort": effort,
                    "input": [{"type": "text", "text": input, "text_elements": []}],
                    **({"outputSchema": schema} if schema else {}),
                },
            }
        )
        waiting_since = time.monotonic()
        output = VisibleMessages()
        last_text_item = None
        text_finished = False
        retrying = False
        draft = []
        original_question = lookup.question if lookup else ""
        source = turn_events(
            events(), tid, assistant, lookup=lookup, limits=limits, steering=steering
        )
        async with aclosing(source) as incoming:
            async for event, response in incoming:
                if event is None:
                    yield response
                    continue
                if steering and steering.receive(event):
                    if lookup:
                        lookup.question = "\n".join(
                            [original_question, *(item["text"] for item in steering.items)]
                        )
                    continue
                method = event.get("method")
                params = event.get("params") or {}
                if params.get("threadId", tid) != tid:
                    continue
                if steering and method == "turn/started":
                    steering.start((send, tid, params["turn"]["id"]))
                if method == "item/tool/call":
                    if not assistant:
                        await send(
                            {"id": event["id"], "error": {"code": -32601, "message": "Unavailable"}}
                        )
                        continue
                    key = params.get("callId") or params.get("itemId")
                    step = {
                        "type": "tool",
                        "ref": key,
                        "label": params["tool"].replace("_", " ").capitalize(),
                    }
                    public = lookup and params["tool"] == "web_search"
                    if response is None:
                        if key and not public:
                            yield dict(
                                step,
                                state="started",
                                **activity(params["tool"], params["arguments"]),
                            )
                        continue
                    result, image, ok = response
                    if limits and limits.stopped:
                        yield {
                            "type": "tool",
                            "label": "Search stopped · summarising available results",
                            "ref": "limit",
                            "state": "finished",
                        }
                    elif key and not public:
                        details[key] = activity(params["tool"], params["arguments"], result, ok)
                        yield dict(step, state="finished", **details[key])
                    content = [{"type": "inputText", "text": result}]
                    if image:
                        content.append(
                            {"type": "inputImage", "imageUrl": "data:image/jpeg;base64," + image}
                        )
                    await send(
                        {"id": event["id"], "result": {"success": ok, "contentItems": content}}
                    )
                    continue
                if method == "error" and params.get("willRetry") and last_text_item is not None:
                    retrying = True
                item = params.get("item") or {}
                # Only the filtered lookup may expose a query or claim a web search.
                if (
                    lookup
                    and item.get("type") == "dynamicToolCall"
                    and item.get("tool") == "web_search"
                ):
                    continue
                if (
                    method == "item/completed"
                    and item.get("type") == "agentMessage"
                    and last_text_item is not None
                    and item.get("id") == last_text_item
                ):
                    text_finished = True
                    # A retried transport can replay part of the same item. Its
                    # completed text is authoritative, independent of chunking.
                    final = item.get("text")
                    if final and final != "".join(draft):
                        yield {"type": "revision"}
                        yield {"type": "delta", "text": final}
                        draft = [final]
                visible = output.read(method, params)
                if visible:
                    if visible.get("type") == "delta":
                        if waiting_since is not None and visible.get("text"):
                            monitoring.stage("first_text", waiting_since)
                            waiting_since = None
                        item_id = params.get("itemId")
                        if retrying or item_id != last_text_item:
                            # A new item replacing an unclosed one is a restart.
                            # Keep genuinely completed, consecutive message parts.
                            if last_text_item is not None and (
                                retrying or not text_finished or (steering and steering.items)
                            ):
                                yield {"type": "revision"}
                            last_text_item = item_id
                            text_finished = retrying = False
                            draft = []
                        draft.append(visible["text"])
                    if visible.get("ref") in details:
                        visible.update(details[visible["ref"]])
                    yield visible
                if method == "error" and not params.get("willRetry"):
                    raise codex_error(params.get("error"))
                if method == "turn/completed":
                    if params["turn"].get("status") != "completed":
                        raise codex_error(params["turn"].get("error"))
                    return
