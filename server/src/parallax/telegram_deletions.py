"""Match Telegram's two deletion event formats against opaque cache IDs."""

import json
from collections import Counter
from contextlib import contextmanager

from telethon import types, utils

from . import tools_files
from .mail import identifier


def scope(peer):
    # Private conversations and basic groups share an account-wide message ID
    # space. Channels (including supergroups) each have their own ID space.
    return peer if utils.resolve_id(peer)[1] is types.PeerChannel else None


class TelegramDeletions:
    def __init__(self, db, dialogs, unread):
        self.db = db
        self.dialogs = dialogs
        self.unread = unread
        self.loading = True
        self.active = Counter()
        self.removed = set()

    def deleted(self, peer, mid):
        return (scope(peer), mid) in self.removed

    @contextmanager
    def delivery(self, peer, mid):
        # Telethon can dispatch deletions while a chat lookup or download awaits.
        key = (peer, mid)
        self.active[key] += 1
        try:
            yield
        finally:
            self.active[key] -= 1
            if not self.active[key]:
                del self.active[key]
                if not self.loading:
                    self.removed.discard((scope(peer), mid))

    def loaded(self):
        # Now the watcher knows every dialog, including ones whose updates
        # arrived before their initial snapshot. Retry the peerless lookups.
        self.loading = False
        self.remove(None, [mid for peer, mid in self.removed if peer is None])
        self.removed.intersection_update((scope(peer), mid) for peer, mid in self.active)

    def remove(self, peer, ids):
        if not ids:
            return
        affected = {peer} if peer is not None else set()
        candidates = (
            [peer] if peer is not None else [p for p in self.dialogs.values() if scope(p) is None]
        )
        paths = []
        with self.db.db() as conn:
            for mid in set(ids):
                matches = {p for p, m in self.active if m == mid and scope(p) == peer}
                if self.loading or matches:
                    self.removed.add((peer, mid))
                # A peerless event is actionable only for an unambiguous match.
                keys = {identifier("Telegram", p, mid): p for p in candidates}
                found = conn.execute(
                    """SELECT id FROM messages WHERE kind='message' AND source='Telegram'
                       AND id IN (SELECT value FROM json_each(?))""",
                    (json.dumps(list(keys)),),
                )
                matches.update(keys[key] for (key,) in found)
                if len(matches) != 1:
                    continue
                target = matches.pop()
                affected.add(target)
                row = conn.execute(
                    """DELETE FROM messages WHERE kind='message' AND source='Telegram'
                       AND id=? AND json_extract(meta,'$.chat')=?
                       RETURNING json_extract(meta,'$.media.path')""",
                    (identifier("Telegram", target, mid), identifier("Telegram", target)),
                ).fetchone()
                if row:
                    from .database import files

                    files.unlink(conn, "message", identifier("Telegram", target, mid))
                if row and row[0]:
                    paths.append(row[0])
        for target in affected:
            self.unread.changed(target)
        for path in paths:
            tools_files.remove_export(self.db.path.parent, path)
