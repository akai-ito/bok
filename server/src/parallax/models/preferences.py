"""Task-specific model choices. Permissions and privacy boundaries always win over overrides."""

import os
from dataclasses import dataclass

from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt

from parallax.database import settings

from . import routing, studio
from .types import Model, Provider, Task


@dataclass(frozen=True, kw_only=True)
class Policy:
    title: str
    description: str
    providers: tuple[Provider, ...] = (Provider.CODEX,)
    timeout_seconds: int = 120
    web_search: bool = False
    shell: bool = False
    retry: bool = False
    max_attempts: int = 1
    reasoning: str | None = None


HOSTED_FIRST = (Provider.CODEX, Provider.STUDIO)
LOCAL_FIRST = (Provider.STUDIO, Provider.CODEX)
LOCAL_ONLY = (Provider.STUDIO,)
DECIDER = (Provider.DECIDER,)

POLICIES = {
    Task.CHAT: Policy(
        title="Chat",
        description="New conversations. The chat picker can override this for one turn.",
        providers=(*HOSTED_FIRST, Provider.AUTO),
        timeout_seconds=1200,
        web_search=True,
        shell=True,
    ),
    Task.DRAFT: Policy(
        title="Draft replies",
        description="Writes a draft for an email you choose.",
        providers=HOSTED_FIRST,
        timeout_seconds=1200,
    ),
    Task.CHAT_TITLE: Policy(
        title="Conversation titles",
        description="Names new conversations on Studio.",
        providers=LOCAL_ONLY,
        timeout_seconds=25,
        reasoning="off",
        retry=True,
    ),
    Task.LIVE_VOICE: Policy(
        title="Calls",
        description="Live voice conversations with Codex.",
        timeout_seconds=1200,
        web_search=True,
        shell=True,
    ),
    Task.INTERACTIVE_ANSWER: Policy(
        title="Call visuals", description="Draws an interactive answer during a call."
    ),
    Task.PUBLIC_LOOKUP: Policy(
        title="Public lookup",
        description="Checks public topics for Studio chat using Codex web search.",
        timeout_seconds=60,
        web_search=True,
    ),
    Task.DAILY_QUOTE: Policy(
        title="Daily quotes",
        description="Chooses a passage for Home.",
        providers=HOSTED_FIRST,
        timeout_seconds=80,
        web_search=True,
        retry=True,
        max_attempts=2,
    ),
    Task.MAIL_REVIEW: Policy(
        title="Mail review",
        description="Reviews new mail and drafts replies in the background.",
        providers=HOSTED_FIRST,
        timeout_seconds=1200,
        web_search=True,
        shell=True,
    ),
    Task.MESSAGE_REVIEW: Policy(
        title="Message review",
        description="Reviews new WhatsApp and Telegram conversations.",
        providers=LOCAL_FIRST,
        timeout_seconds=1200,
        web_search=True,
        shell=True,
    ),
    Task.LEARNING: Policy(
        title="Mail and account history",
        description="Learns patterns from mail, calendar and contacts.",
        providers=HOSTED_FIRST,
        timeout_seconds=1200,
        retry=True,
    ),
    Task.MESSAGE_LEARNING: Policy(
        title="Message history",
        description="Learns patterns from past WhatsApp and Telegram messages.",
        providers=LOCAL_FIRST,
        timeout_seconds=1200,
        retry=True,
    ),
    Task.DISCOVERY_SELECTION: Policy(
        title="Discovery selection",
        description="Chooses topics from private context on Studio.",
        providers=LOCAL_ONLY,
        timeout_seconds=200,
        retry=True,
    ),
    Task.DISCOVERY: Policy(
        title="Discovery research",
        description="Researches public topics with web search.",
        timeout_seconds=200,
        web_search=True,
        retry=True,
    ),
    Task.DISCOVERY_MEDIA: Policy(
        title="Discovery media",
        description="Finds artwork and sources with web search.",
        timeout_seconds=200,
        web_search=True,
        retry=True,
    ),
    Task.ROUTING: Policy(
        title="Automatic routing",
        description="Chooses a provider for Auto chat on Studio.",
        providers=DECIDER,
        timeout_seconds=routing.DECISION_TIMEOUT_SECONDS,
    ),
    Task.EDITORIAL: Policy(
        title="Magazine ordering",
        description="Scores stories for the opening of Discoveries on Studio.",
        providers=DECIDER,
        timeout_seconds=routing.DECISION_TIMEOUT_SECONDS,
    ),
}


class Overrides(BaseModel):
    model_config = ConfigDict(extra="forbid", frozen=True)

    provider: Provider | None = None
    model: str | None = Field(default=None, min_length=1, max_length=128)
    reasoning: str | None = Field(default=None, min_length=1, max_length=32)
    web_search: StrictBool | None = None
    shell: StrictBool | None = None
    timeout_seconds: StrictInt | None = Field(default=None, ge=1, le=1200)
    max_attempts: StrictInt | None = Field(default=None, ge=1, le=3)


class Effective(Overrides):
    provider: Provider
    model: str
    web_search: bool
    shell: bool
    timeout_seconds: int
    max_attempts: int

    def selected(self) -> Model:
        return Model(provider=self.provider, name=self.model, reasoning=self.reasoning)


def fields(task: Task, provider: Provider) -> list[str]:
    policy = POLICIES[task]
    allowed = []
    if len(policy.providers) > 1:
        allowed.append("provider")
    if provider == Provider.CODEX:
        allowed.append("model")
    if provider in (Provider.CODEX, Provider.STUDIO) and task != Task.LIVE_VOICE:
        allowed.append("reasoning")
    if task == Task.CHAT or (
        task in {Task.DAILY_QUOTE, Task.MAIL_REVIEW, Task.MESSAGE_REVIEW, Task.LIVE_VOICE}
        and provider == Provider.CODEX
    ):
        allowed.append("web_search")
    if policy.shell:
        allowed.append("shell")
    allowed.append("timeout_seconds")
    if policy.retry:
        allowed.append("max_attempts")
    return allowed


def _defaults(task: Task, provider: Provider, access: settings.Access) -> Effective:
    policy = POLICIES[task]
    if provider not in policy.providers:
        raise ValueError("Choose a provider available for this task.")
    model = {Provider.STUDIO: studio.LOCAL, Provider.DECIDER: routing.DECIDER}.get(
        provider, routing.DEFAULT_MODEL
    )
    shell = (
        access.background_full
        if task in {Task.MAIL_REVIEW, Task.MESSAGE_REVIEW}
        else access.chat_full
    )
    return Effective(
        provider=provider,
        model=model,
        reasoning=policy.reasoning,
        web_search=policy.web_search and (provider != Provider.STUDIO or task == Task.CHAT),
        shell=policy.shell and shell,
        timeout_seconds=policy.timeout_seconds,
        max_attempts=policy.max_attempts,
    )


def _merge(task: Task, overrides: Overrides, access: settings.Access) -> Effective:
    provider = overrides.provider or POLICIES[task].providers[0]
    base = _defaults(task, provider, access)
    changes = overrides.model_dump(exclude_none=True)
    if changes.keys() - set(fields(task, provider)):
        raise ValueError("That setting is unavailable for this task and provider.")
    if not base.shell:
        changes.pop("shell", None)
    return base.model_copy(update=changes)


def _updated(task: Task, previous: Overrides, patch: Overrides) -> Overrides:
    values = previous.model_dump(exclude_none=True)
    changes = patch.model_dump(exclude_unset=True)
    default = POLICIES[task].providers[0]
    if "provider" in changes and (patch.provider or default) != (previous.provider or default):
        values.pop("model", None)
        values.pop("reasoning", None)
        if task != Task.CHAT:
            values.pop("web_search", None)
    if "model" in changes and patch.model != previous.model:
        values.pop("reasoning", None)
    return Overrides.model_validate(values | changes)


def saved(db) -> dict[str, Overrides]:
    with db.db() as conn:
        rows = settings.model_overrides(conn)
    return {key: Overrides.model_validate_json(raw) for key, raw in rows.items()}


def resolve(db, task: Task, *, turn: Overrides | None = None) -> Effective:
    overrides = saved(db).get(task, Overrides())
    if turn is not None:
        overrides = _updated(task, overrides, turn)
    access = settings.load(db.path.parent).access if POLICIES[task].shell else settings.Access()
    return _merge(task, overrides, access)


def describe(db) -> list[dict]:
    rows = saved(db)
    access = settings.load(db.path.parent).access
    result = []
    for task, policy in POLICIES.items():
        overrides = rows.get(task, Overrides())
        effective = _merge(task, overrides, access)
        defaults = _defaults(task, effective.provider, access).model_copy(
            update={"provider": policy.providers[0]}
        )
        sources = {key: "Override" for key in overrides.model_dump(exclude_none=True)}
        variable = {Provider.STUDIO: "PARALLAX_LOCAL", Provider.DECIDER: "PARALLAX_DECIDER"}.get(
            effective.provider, "PARALLAX_MODEL"
        )
        if not overrides.model and os.getenv(variable):
            sources["model"] = "Environment"
        if policy.shell and not defaults.shell:
            sources["shell"] = "Access disabled"
        result.append(
            {
                "task": task,
                "title": policy.title,
                "description": policy.description,
                "providers": policy.providers,
                "fields": fields(task, effective.provider),
                "defaults": defaults,
                "overrides": overrides.model_dump(exclude_none=True),
                "effective": effective,
                "sources": sources,
            }
        )
    return result


def change(db, task: Task, patch: Overrides) -> Overrides:
    return _updated(task, saved(db).get(task, Overrides()), patch)


def validate(db, task: Task, values: Overrides) -> Effective:
    return _merge(task, values, settings.load(db.path.parent).access)


def save(db, task: Task, values: Overrides) -> None:
    validate(db, task, values)
    raw = values.model_dump_json(exclude_none=True)
    with db.db() as conn:
        settings.save_model(conn, task, raw if raw != "{}" else None)
