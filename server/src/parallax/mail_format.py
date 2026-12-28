"""Build passive email alternatives from formatted tool drafts."""

import re
from html import escape
from html.parser import HTMLParser

from markdown_it import MarkdownIt

from .mail_reading import web_link
from .mailbox import MailError

_MARKDOWN = MarkdownIt("commonmark", {"breaks": True}).enable(["strikethrough", "table"])
_BLOCK = {"p", "div", "blockquote", "pre", "ul", "ol", "li", "tr", "hr"} | {
    f"h{n}" for n in range(1, 7)
}
_INLINE = {"a", "b", "strong", "i", "em", "s", "del", "u", "code", "br", "sub", "sup"}
_SAFE = _BLOCK | _INLINE | {"table", "thead", "tbody", "th", "td"}
_HIDDEN = {"script", "style", "head", "title", "template", "iframe", "svg", "object"}


class Body(HTMLParser):
    """Reconstruct tags, never copying arbitrary HTML attributes or remote media."""

    def __init__(self):
        super().__init__()
        self.rich = []
        self.text = []
        self.href = None
        self.lists = []
        self.hidden = self.pre = 0

    def handle_starttag(self, tag, attrs):
        if tag in _HIDDEN:
            self.hidden += 1
        if self.hidden:
            return
        if tag == "img":
            raise MailError("Attach images using files instead of an inline image link.")
        if tag not in _SAFE:
            return
        attribute = ""
        if tag == "a":
            url = dict(attrs).get("href") or ""
            if web_link(url) or re.fullmatch(r"mailto:[\w.+-]+@[\w.-]+", url):
                self.href = url
                attribute = f' href="{escape(url)}"'
        elif tag in {"ol", "ul"}:
            self.lists.append(1 if tag == "ol" else None)
        elif tag == "pre":
            self.pre += 1
        self.rich.append(f"<{tag}{attribute}>")
        if (tag in _BLOCK or tag == "br") and not (self.text and self.text[-1] == "> "):
            self.text.append("\n")
        if tag == "li":
            if self.lists and self.lists[-1] is not None:
                self.text.append(f"{self.lists[-1]}. ")
                self.lists[-1] += 1
            else:
                self.text.append("• ")
        if tag == "blockquote":
            self.text.append("> ")

    def handle_endtag(self, tag):
        if tag in _HIDDEN:
            self.hidden = max(0, self.hidden - 1)
            return
        if self.hidden or tag not in _SAFE or tag in {"br", "hr"}:
            return
        self.rich.append(f"</{tag}>")
        if tag in {"ol", "ul"} and self.lists:
            self.lists.pop()
        if tag == "pre":
            self.pre = max(0, self.pre - 1)
        if tag == "a" and self.href:
            url = self.href.removeprefix("mailto:")
            if not self.text or self.text[-1] != url:
                self.text.append(f" ({url})")
            self.href = None
        if tag in {"p", "div", "pre", "blockquote", "ol", "ul"}:
            self.text.append("\n")
        if tag in {"th", "td"}:
            self.text.append("\t")

    def handle_data(self, data):
        if self.hidden:
            return
        if not self.pre:
            data = data.strip("\n")
            if self.lists and self.rich and self.rich[-1] == "<li>":
                data = re.sub(r"^\[[xX]\] ", "☑ ", data)
                data = re.sub(r"^\[ \] ", "☐ ", data)
        if data:
            self.rich.append(escape(data, quote=False))
            self.text.append(data)


def alternatives(body):
    tokens = _MARKDOWN.parse(body)
    simple = {"paragraph_open", "paragraph_close", "inline", "text", "softbreak"}
    if all(t.type in simple for block in tokens for t in [block, *(block.children or [])]):
        return body, None
    reader = Body()
    reader.feed(_MARKDOWN.renderer.render(tokens, _MARKDOWN.options, {}))
    reader.close()
    plain = re.sub(r"\n{3,}", "\n\n", "".join(reader.text)).strip()
    if not plain:
        raise MailError("Specify visible draft text.")
    return plain, "".join(reader.rich)
