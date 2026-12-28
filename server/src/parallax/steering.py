"""One active reply owns one steering channel. Only acknowledged input enters history."""

import asyncio
from uuid import UUID

from pydantic import BaseModel, Field


class FollowUp(BaseModel):
    id: UUID
    text: str = Field(min_length=1, max_length=12000)


class Inactive(Exception):
    pass


class Steering:
    def __init__(self, publish):
        self.publish = publish
        self.items = []
        self.active = False
        self.native = None
        self.pending = {}
        self.consumed = 0

    def start(self, native=None):
        self.native = native
        self.active = True
        self.publish({"type": "steerable"})

    def close(self):
        self.active = False
        for _, ack in self.pending.values():
            if not ack.done():
                ack.set_result(False)
        self.pending.clear()

    def accept(self, item):
        self.items.append(item)
        self.publish({"type": "steer", "steers": list(self.items)})

    async def send(self, item):
        for prior in self.items:
            if item["id"] == prior["id"]:
                if item != prior:
                    raise Inactive
                return
        if not self.active or not item["text"].strip():
            raise Inactive
        if not self.native:
            self.accept(item)
            return
        transmit, tid, turn = self.native
        key = "steer-" + item["id"]
        if key in self.pending:
            previous, ack = self.pending[key]
            if previous != item:
                raise Inactive
        else:
            ack = asyncio.get_running_loop().create_future()
            self.pending[key] = (item, ack)
            await transmit(
                {
                    "id": key,
                    "method": "turn/steer",
                    "params": {
                        "threadId": tid,
                        "expectedTurnId": turn,
                        "clientUserMessageId": item["id"],
                        "input": [{"type": "text", "text": item["text"], "text_elements": []}],
                    },
                }
            )
        if not await asyncio.shield(ack):
            raise Inactive

    def receive(self, event):
        key = event.get("id")
        if key not in self.pending or "method" in event:
            return False
        item, ack = self.pending.pop(key)
        ok = (event.get("result") or {}).get("turnId") == self.native[2]
        if ok:
            self.accept(item)
        ack.set_result(ok)
        return True

    @property
    def changed(self):
        return len(self.items) > self.consumed

    def inject(self, messages):
        for item in self.items[self.consumed :]:
            messages.append({"role": "user", "content": item["text"]})
        self.consumed = len(self.items)
