"""Build private inputs for background work separately from the task instructions."""

from parallax.prompts import Prompt, json_input, render, sections


def review(
    *, mail: bool, owner_preferences: dict, exchange: dict, blocked_actions: list[dict] | None
) -> Prompt:
    delivery = render("background/delivery.md")
    if blocked_actions is not None:
        # Even an empty action log identifies a blocked sender. Exclude the exchange.
        return Prompt(
            instructions=sections(render("background/blocked.md"), delivery),
            input=json_input(
                {
                    "blocked_actions": [
                        {"name": action["name"], "ok": action["ok"]} for action in blocked_actions
                    ]
                }
            ),
        )
    return Prompt(
        instructions=sections(
            render("background/review.md"),
            render("background/mail.md" if mail else "background/messages.md"),
            render("background/records.md"),
            delivery,
            render("background/verbatim.md") if mail else None,
        ),
        input=json_input({"owner_preferences": owner_preferences, "exchange": exchange}),
    )


def learning(*, provider: str, previous_reference: str, history: list[list]) -> Prompt:
    return Prompt(
        instructions=render("background/learning.md"),
        input=json_input(
            {"provider": provider, "previous_reference": previous_reference, "history": history}
        ),
    )
