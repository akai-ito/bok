"""Passive mail rendering for the phone. Never load sender-hosted resources."""

import base64
import io
import re
from html.parser import HTMLParser
from urllib.parse import unquote, urlsplit

from PIL import Image, ImageOps

_BLOCKS = {"p", "li", "div", "br", "tr", "blockquote", "section", "hr"}
_HEADINGS = {"h1", "h2", "h3", "h4", "h5", "h6"}
_HIDDEN = {"script", "style", "head", "title", "template", "iframe", "svg", "object"}


def web_link(value):
    if not value or len(value) > 2048 or re.search(r"[\s\x00-\x1f\\]", value):
        return None
    try:
        url = urlsplit(value)
        if url.scheme in {"https", "http"} and url.hostname and url.username is None:
            return value
    except ValueError:
        pass
    return None


def thumbnail(part):
    try:
        with Image.open(
            io.BytesIO(part.get_payload(decode=True)), formats=["JPEG", "PNG", "GIF", "WEBP"]
        ) as img:
            if min(img.size) <= 1 or img.width * img.height > 12_000_000:
                return None
            img.thumbnail((900, 900))
            buffer = io.BytesIO()
            oriented = ImageOps.exif_transpose(img)
            if "A" in oriented.getbands() or "transparency" in oriented.info:
                oriented.convert("RGBA").save(buffer, "PNG")
            else:
                oriented.convert("RGB").save(buffer, "JPEG", quality=85)
            if buffer.tell() <= 512_000:
                return base64.b64encode(buffer.getvalue()).decode()
    except (OSError, ValueError, TypeError, Image.DecompressionBombError):
        pass
    return None


class Reader(HTMLParser):
    def __init__(self, letter):
        super().__init__()
        self.images = {
            str(p["Content-ID"]).strip("<>"): p
            for p in letter.walk()
            if p["Content-ID"]
            and p.get_content_maintype() == "image"
            and p.get_content_disposition() != "attachment"
        }
        self.blocks = []
        self.runs = []
        self.hidden = self.quote = self.heading = self.count = 0
        self.link = None
        self.remaining = 1_000_000

    def flush(self):
        if self.runs:
            self.blocks.append(
                {"runs": self.runs, "quoted": bool(self.quote), "heading": bool(self.heading)}
            )
            self.runs = []

    def handle_starttag(self, tag, attrs):
        if tag in _HIDDEN:
            self.hidden += 1
        if self.hidden:
            return
        attrs = dict(attrs)
        if tag in _BLOCKS or tag in _HEADINGS:
            self.flush()
            if tag == "blockquote":
                self.quote += 1
            if tag in _HEADINGS:
                self.heading += 1
            if tag == "li":
                self.handle_data("• ")
        elif tag == "a":
            self.link = web_link(attrs.get("href"))
        elif tag == "img":
            alt = (attrs.get("alt") or "").strip()[:250]
            src = attrs.get("src") or ""
            part = self.images.pop(unquote(src[4:]), None) if src[:4].lower() == "cid:" else None
            if part is not None and self.count < 8:
                self.count += 1
                if image := thumbnail(part):
                    self.flush()
                    self.blocks.append({"image": image, "alt": alt, "link": self.link})
                    return
            if alt:
                self.handle_data(alt)

    def handle_endtag(self, tag):
        if tag in _HIDDEN:
            self.hidden = max(0, self.hidden - 1)
        if self.hidden:
            return
        if tag in _BLOCKS or tag in _HEADINGS:
            self.flush()
            if tag == "blockquote":
                self.quote = max(0, self.quote - 1)
            if tag in _HEADINGS:
                self.heading = max(0, self.heading - 1)
        elif tag == "a":
            self.link = None
        elif tag in ("td", "th") and self.runs:
            self.handle_data(" ")

    def handle_data(self, data):
        if self.hidden:
            return
        text = re.sub(r"\s+", " ", data)
        if not self.runs:
            text = text.lstrip()
        if text:
            self.remaining -= len(text) + len(self.link or "") + 120
            if self.remaining < 0:
                raise ValueError("Mail formatting exceeds the preview budget.")
            self.runs.append({"text": text, "link": self.link})


def blocks(letter):
    html = letter.get_body(preferencelist=("html",))
    if not html:
        return []
    try:
        content = html.get_content(errors="replace")
        if len(content) > 1_000_000:
            return []
        reader = Reader(letter)
        reader.feed(content)
        reader.close()
        reader.flush()
        return reader.blocks
    except (LookupError, UnicodeError, ValueError):
        return []
