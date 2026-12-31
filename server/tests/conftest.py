"""Replace only the provider boundary in feature tests, retaining real model execution rules."""

import pytest

from parallax.database.settings import save as save_settings
from parallax.models import runner


@pytest.fixture
def onboarded(tmp_path):
    """Opt in to an activated owner without connecting accounts or starting any services."""
    save_settings(tmp_path, {"complete": True})
    return tmp_path


@pytest.fixture
def fake_model(monkeypatch):
    def install(respond):
        async def events(*, model, input, query, web_search, tools, **options):
            options.update(model=model.name, search=web_search, effort=model.reasoning)
            if tools is not None:
                options["assistant"] = tools
            async for event in respond(model.provider.value, query, input, **options):
                yield event

        monkeypatch.setattr(runner, "_provider_events", events)

    return install
