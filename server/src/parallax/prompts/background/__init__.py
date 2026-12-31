"""Build private inputs for background work separately from the task instructions."""

from parallax.prompts import Prompt, json_input, render


def review(
    *, mail: bool, owner_preferences: dict, exchange: dict, blocked_actions: list[dict] | None
) -> Prompt:
    # A blocked sender still needs the warning when mailbox writes are off and the log is empty.
    data: dict[str, object] = {"owner_preferences": owner_preferences, "exchange": exchange}
    if blocked_actions is not None:
        data["blocked_actions"] = blocked_actions
    return Prompt(
        instructions=render(
            "background/review.md.j2", mail=mail, blocked_sender=blocked_actions is not None
        ),
        input=json_input(data),
    )


def audit(examples: list[dict], *, first_number: int) -> Prompt:
    return Prompt(
        instructions=render("background/audit.md"),
        input=json_input({str(i): entry for i, entry in enumerate(examples, first_number)}),
    )


def learning(*, provider: str, previous_reference: str, history: list[list]) -> Prompt:
    return Prompt(
        instructions=render("background/learning.md"),
        input=json_input(
            {"provider": provider, "previous_reference": previous_reference, "history": history}
        ),
    )
