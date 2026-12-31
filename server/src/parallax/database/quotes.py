"""History is append-only. The prompt decides how far back to look."""

from datetime import UTC, date, datetime
from uuid import uuid4

from pydantic import BaseModel, ConfigDict, Field

from .connection import Database


class Passage(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    text: str = Field(min_length=4, max_length=180)
    author: str = Field(min_length=1, max_length=80)
    source: str = Field(min_length=2, max_length=150)
    reason: str = Field(min_length=4, max_length=250)


class DailyQuote(Passage):
    day: date
    id: str = Field(default_factory=lambda: str(uuid4()))


def recent(db: Database, *, limit: int) -> list[DailyQuote]:
    with db.db() as conn:
        rows = conn.execute(
            """SELECT id,day,text,author,source,reason FROM quotes
                          ORDER BY selection_order DESC LIMIT ?""",
            (limit,),
        )
        return [DailyQuote.model_validate(dict(row)) for row in rows]


def add(db: Database, quote: DailyQuote) -> None:
    with db.db() as conn:
        conn.execute(
            """INSERT INTO quotes(id,day,selection_order,selected_at,text,author,source,reason)
                      SELECT :id,:day,coalesce(max(selection_order),0)+1,:selected_at,:text,:author,:source,:reason
                      FROM quotes""",
            quote.model_dump(mode="json") | {"selected_at": datetime.now(UTC).isoformat()},
        )


def opening_questions(db: Database, *, limit: int) -> list[str]:
    # Use one opening question per active chat to avoid over-weighting long threads.
    with db.db() as conn:
        return [
            row[0]
            for row in conn.execute(
                """SELECT substr(question,1,280)
                 FROM turns t JOIN chats c ON c.id=t.thread
                 WHERE c.archived=0 AND c.kind='chat' AND t.status='complete'
                 AND coalesce(json_extract(t.result,'$.update'),0)=0
                 AND t.rowid=(SELECT min(other.rowid) FROM turns other WHERE other.thread=t.thread)
                 ORDER BY t.date DESC LIMIT ?""",
                (limit,),
            )
        ]


def recent_saves(db: Database, *, limit: int) -> list[str]:
    with db.db() as conn:
        return [
            row[0]
            for row in conn.execute(
                "SELECT substr(title,1,130) FROM saved_library ORDER BY date DESC LIMIT ?", (limit,)
            )
        ]
