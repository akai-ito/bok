"""Enforce Studio's existing execution limits even with a fixed thread tool list."""

import json
from collections import Counter

from parallax.prompts import render

from .errors import ModelError


def page_key(name, args):
    if name == "search_sources" and isinstance(args, dict):
        return json.dumps(
            {k: v for k, v in args.items() if k not in {"offset", "limit"}}, sort_keys=True
        )
    return None


class ToolLimits:
    def __init__(self):
        self.attempts = Counter()
        self.exhausted = set()
        self.failed = 0
        self.stopped = False

    def allow(self, name, args):
        if self.stopped:
            raise ModelError("Studio requested more tools after the search stopped.")
        key = (name, json.dumps(args, sort_keys=True))
        self.stopped = (
            self.attempts[key] >= 2
            or self.failed >= 4
            or self.attempts.total() >= 48
            or bool(page_key(name, args) in self.exhausted and args.get("offset"))
        )
        if not self.stopped:
            self.attempts[key] += 1
        return not self.stopped

    def record(self, name, args, result):
        text, _, ok = result
        self.failed = 0 if ok else self.failed + 1
        if ok and (page := page_key(name, args)):
            try:
                data = json.loads(text)
            except ValueError:
                return  # Large results can be shortened before delivery.
            if isinstance(data, dict) and data.get("next_offset") is None:
                self.exhausted.add(page)

    def stopped_result(self):
        return json.dumps({"error": render("shared/tool-limit.md")}), None, False
