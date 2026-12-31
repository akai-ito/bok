"""Replace only the provider boundary in feature tests, retaining real model execution rules."""

import pytest

from parallax.models import runner


@pytest.fixture
def fake_model(monkeypatch):
    def install(respond):
        async def events(*, model, prompt, query, web_search, tools, **options):
            options.update(model=model.name, search=web_search, effort=model.reasoning)
            if tools is not None:
                options["assistant"] = tools
            async for event in respond(model.provider.value, query, prompt, **options):
                yield event

        monkeypatch.setattr(runner, "_provider_events", events)

    return install
