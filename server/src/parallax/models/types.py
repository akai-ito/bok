"""Inputs shared by completed and streaming model calls."""

from dataclasses import dataclass, field
from enum import StrEnum
from typing import Literal, NotRequired, TypedDict


class Task(StrEnum):
    """Only identifies the work in logs and metrics. Never selects a provider or prompt."""

    CHAT = "chat"
    CHAT_TITLE = "chat_title"
    DRAFT = "draft"
    DAILY_QUOTE = "daily_quote"
    MAIL_REVIEW = "mail_review"
    MESSAGE_REVIEW = "message_review"
    LEARNING = "learning"
    AUDIT = "audit"
    DISCOVERY = "discovery"
    DISCOVERY_MEDIA = "discovery_media"
    INTERACTIVE_ANSWER = "interactive_answer"
    PUBLIC_LOOKUP = "public_lookup"
    ROUTING = "routing"
    SHADOW = "shadow"
    EDITORIAL = "editorial"
    LIVE_VOICE = "live_voice"


class Provider(StrEnum):
    CODEX = "codex"
    STUDIO = "studio"
    AUTO = "auto"
    DECIDER = "decider"


@dataclass(frozen=True, kw_only=True)
class Model:
    provider: Provider
    name: str
    reasoning: str | None = None
    lookup_model: str | None = None

    @classmethod
    def codex(cls, name: str, *, reasoning: str | None = None) -> "Model":
        return cls(provider=Provider.CODEX, name=name, reasoning=reasoning)

    @classmethod
    def studio(cls, *, reasoning: str | None = None, lookup_model: str | None = None) -> "Model":
        from .studio import LOCAL

        return cls(
            provider=Provider.STUDIO, name=LOCAL, reasoning=reasoning, lookup_model=lookup_model
        )


@dataclass(slots=True)
class Evidence:
    """Public links returned by completed searches for this attempt."""

    searched: bool = False
    links: list[dict] = field(default_factory=list)


class TextDelta(TypedDict):
    type: Literal["delta"]
    text: str


class Revision(TypedDict):
    type: Literal["revision"]


class Status(TypedDict):
    type: Literal["model", "notice", "title"]
    label: str


class ToolEvent(TypedDict):
    type: Literal["tool"]
    label: str
    ref: str
    state: Literal["started", "finished"]
    engine: NotRequired[str]
    failed: NotRequired[bool]
    links: NotRequired[list[dict]]


type Event = TextDelta | Revision | Status | ToolEvent
