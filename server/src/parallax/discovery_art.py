"""Find a single usable publisher image on a discovery's checked public pages."""

import asyncio
import io
import re
import socket
import unicodedata
from html.parser import HTMLParser
from ipaddress import ip_address
from urllib.parse import parse_qsl, unquote, urljoin, urlsplit

import httpx
from PIL import Image

PAGE_LIMIT = 512 * 1024
IMAGE_LIMIT = 8 * 1024 * 1024
FORMATS = {"image/jpeg": "JPEG", "image/png": "PNG", "image/webp": "WEBP"}
IMAGE_OPTIONS = {
    "auto",
    "crop",
    "dpr",
    "fit",
    "fill",
    "fill-color",
    "fm",
    "format",
    "h",
    "height",
    "q",
    "quality",
    "resize",
    "size",
    "v",
    "ver",
    "w",
    "width",
}
TRACKER = re.compile(
    r"(?i)(?:^|[./_-])(?:analytics|beacon|click|doubleclick|facebook|google-analytics|"
    r"googletagmanager|pixel|track|tracker|tracking)(?:[./_-]|$)"
)


def _link(raw, page=None):
    from .discovery_context import checked_link

    if not isinstance(raw, str) or not raw or len(raw) > 2048 or re.search(r"[\x00-\x1f\\]", raw):
        return None
    try:
        url = checked_link(urljoin(page, raw) if page else raw)
        if not url:
            return None
        parts = urlsplit(url)
        host = parts.hostname or ""
        if (
            not re.fullmatch(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*", host)
            or host.endswith((".lan", ".home", ".arpa", ".onion"))
            or TRACKER.search(host + unquote(parts.path))
            or (parts.query and not page)
        ):
            return None
        # Allow ordinary CDN size/format options, never signed, account or tracking links.
        for name, value in parse_qsl(
            parts.query, strict_parsing=True, keep_blank_values=True, max_num_fields=12
        ):
            if name.lower() not in IMAGE_OPTIONS or not re.fullmatch(r"[\w.,-]{1,40}", value):
                return None
        return parts._replace(fragment="").geturl()
    except ValueError:
        return None


async def _fetch(url, *, image, gpx=False):
    """Connect to the checked IP directly, keeping TLS verification on the publisher name."""
    host = urlsplit(url).hostname
    addresses = await asyncio.get_running_loop().getaddrinfo(
        host + ".", 443, type=socket.SOCK_STREAM
    )
    ips = [ip_address(addr[4][0]) for addr in addresses]
    if not ips or any(
        not ip.is_global
        or ip.is_multicast
        or ip.is_reserved
        or (ip.version == 6 and (ip.is_site_local or ip.ipv4_mapped or ip.sixtofour or ip.teredo))
        for ip in ips
    ):
        return None
    ip = min(ips, key=lambda address: address.version)
    accepted = FORMATS if image else ("text/html",)
    if gpx:
        accepted = (
            "application/gpx+xml",
            "application/octet-stream",
            "application/xml",
            "text/xml",
        )
    request = httpx.Request(
        "GET",
        httpx.URL(url).copy_with(host=str(ip)),
        headers={
            "Host": host,
            "Accept": ", ".join(accepted),
            "Accept-Encoding": "identity",
        },
        extensions={"sni_hostname": host, "timeout": httpx.Timeout(4).as_dict()},
    )
    # One connection per request. No cookies, redirects, proxy or referrer.
    async with httpx.AsyncHTTPTransport(trust_env=False) as transport:
        response = await transport.handle_async_request(request)
        try:
            mime = response.headers.get("content-type", "").split(";")[0].strip().lower()
            if (
                response.status_code != 200
                or response.headers.get("content-encoding", "identity") != "identity"
                or mime not in accepted
            ):
                return None
            data = bytearray()
            async for chunk in response.aiter_raw():
                if image and len(data) + len(chunk) > IMAGE_LIMIT:
                    return None
                if gpx and len(data) + len(chunk) > PAGE_LIMIT:
                    return None
                if not image and not gpx and len(data) + len(chunk) >= PAGE_LIMIT:
                    data.extend(chunk[: PAGE_LIMIT - len(data)])
                    break
                data.extend(chunk)
            return mime, data
        finally:
            await response.aclose()


def _usable(mime, content):
    with Image.open(io.BytesIO(content), formats=[FORMATS[mime]]) as picture:
        w, h = picture.size
        if (
            w * h > 24_000_000
            or w < 150
            or h < 120
            or max(w, h) < 220
            or w > 4 * h
            or h > 3 * w
            or getattr(picture, "is_animated", False)
        ):
            return False
        # Decode actual pixels. Reject blank placeholders and transparent spacers.
        picture.thumbnail((96, 96))
        pixels = picture.convert("RGBA")
        return pixels.getbbox() is not None and any(hi - lo > 12 for lo, hi in pixels.getextrema())


def picture_size(mime, content):
    # Some publisher CDNs serve WebP with a JPEG header. Verify the actual file format.
    with Image.open(io.BytesIO(content), formats=list(FORMATS.values())) as image:
        actual = Image.MIME[image.format]
        return image.size if _usable(actual, content) else None


async def fetch(url, *, image):
    try:
        result = await _fetch(url, image=image)
        if not result:
            return None
        if image:
            return await asyncio.to_thread(picture_size, *result)
        return result[1]
    except (
        OSError,
        ValueError,
        SyntaxError,
        Image.DecompressionBombError,
        httpx.HTTPError,
        httpx.InvalidURL,
    ):
        return None


def _words(text):
    letters = unicodedata.normalize("NFKD", text.casefold())
    plain = "".join(c for c in letters if not unicodedata.combining(c))
    return " ".join(re.findall(r"[^\W_]+", plain))


class _Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.titles = []
        self.in_title = False
        self.in_head = True
        self.images = []

    def handle_starttag(self, tag, attrs):
        fields = {key: value or "" for key, value in attrs}
        if len(self.images) >= 100:
            return
        if tag == "body":
            self.in_head = self.in_title = False
        if (self.in_head and tag == "title") or tag == "h1":
            self.in_title = True
        if self.in_head and tag == "meta":
            field = (fields.get("property") or fields.get("name", "")).lower()
            value = fields.get("content", "")
            if field in ("og:title", "twitter:title", "og:site_name"):
                self.titles.append(value)
            if field in (
                "og:image",
                "og:image:url",
                "og:image:secure_url",
                "twitter:image",
                "twitter:image:src",
            ):
                self.images.append((value, "", True))
        if self.in_head and tag == "link" and fields.get("rel", "").lower() == "image_src":
            self.images.append((fields.get("href"), "", True))
        if tag == "img" and not any(
            re.fullmatch(r"\s*(?:[1-9]|1[0-6])(?:px)?\s*", fields.get(axis, ""))
            for axis in ("width", "height")
        ):
            alt = fields.get("alt") or fields.get("aria-label") or fields.get("title", "")
            # Responsive and lazy-loaded images often have a zero-size placeholder.
            # Prefer a useful rendition and retain the original as a second option.
            variants = {}
            for part in (fields.get("data-srcset") or fields.get("srcset", "")).split(","):
                pair = part.split()
                if len(pair) == 2 and re.fullmatch(r"[0-9]{2,4}w", pair[1]):
                    variants[int(pair[1][:-1])] = pair[0]
            if variants:
                self.images.append(
                    (variants[min(variants, key=lambda w: abs(w - 1000))], alt, False)
                )
            src = (
                fields.get("data-src")
                or fields.get("data-lazy-src")
                or fields.get("data-lazy")
                or fields.get("src")
            )
            if src:
                self.images.append((src, alt, False))

    def handle_data(self, data):
        if self.in_title:
            self.titles.append(data)

    def handle_endtag(self, tag):
        if tag == "head":
            self.in_head = self.in_title = False
        if tag in ("title", "h1"):
            self.in_title = False

    def candidates(self, content, page, subject, category):
        try:
            self.feed(content.decode("utf-8", "replace"))
            self.close()
        except (AssertionError, ValueError):  # HTMLParser rejects malformed declarations.
            return []
        site = urlsplit(page)
        name = _words(subject)
        key = name.replace(" ", "")

        def identifies(value):
            words = _words(value)
            return f" {name} " in f" {words} " or key in words.split()

        brand = category in ("company", "technology", "service")
        domains = site.hostname.split(".")[:-1]
        own_site = any(identifies(label) for label in domains)
        # The official masthead can reverse a festival's name and location.
        if category == "festival":
            event_name = "".join(
                w for w in name.split() if w not in {"film", "festival", "international", "ai"}
            )
            if len(event_name) >= 6 and event_name in domains:
                own_site = True
        if not own_site and not any(identifies(v) for v in [unquote(site.path), *self.titles]):
            return []
        ranked = {}
        for raw, alt, share in self.images:
            url = _link(raw, page)
            if not url or url == page:
                continue
            path = unquote(urlsplit(url).path).lower()
            if re.search(
                r"avatar|favicon|headshot|placeholder|sprite|default|no[-_]?image|\.svg$|\.ico$",
                path,
            ):
                continue
            filename = path.split("/")[-1]
            exact = identifies(filename) or identifies(alt)
            logo = "logo" in path or "logo" in alt.lower()
            site_logo = (
                logo
                and own_site
                and _words(alt) in ("", "logo")
                and re.fullmatch(r"logo(?:[-_]\w+)?\.\w+", filename)
            )
            if logo and not (brand and (site_logo or exact)):
                continue
            hero = category in ("restaurant", "venue", "travel") and _words(alt) in (
                "main highlight image",
                "landing page image",
                "hero image",
                "restaurant interior",
            )
            if not (share or exact or site_logo or hero):
                continue
            # Prefer the named cover or poster over a publisher's generic share card.
            cover = category in ("book", "film") and exact
            score = 3 if cover or hero else 2 if share and not logo else 1 if exact else 0
            ranked[url] = max(ranked.get(url, 0), score)
        return sorted(ranked, key=ranked.get, reverse=True)


async def publisher_art(item, category=None):
    """Return a credited picture for an unillustrated verified entry, without changing it."""
    from .discovery_context import topic_category

    meta = item.get("meta") or {}
    details = meta.get("discovery")
    subject = meta.get("topic")
    if (
        item.get("kind") not in ("discovery", "saved")
        or not details
        or details.get("images")
        or meta.get("restricted")
        or meta.get("state") == "dismissed"
        or meta.get("reading") == "hidden"
        or not subject
        or len(_words(subject).replace(" ", "")) < 3
    ):
        return None
    category = category or meta.get("category") or (item.get("id") and topic_category(item))
    pages = [meta.get("link"), *(ref.get("url") for ref in details.get("references", []))]
    seen = set()
    try:
        async with asyncio.timeout(12):
            for page in list(dict.fromkeys(url for raw in pages if (url := _link(raw))))[:3]:
                try:
                    result = await _fetch(page, image=False)
                    if not result:
                        continue
                    candidates = await asyncio.to_thread(
                        _Page().candidates, result[1], page, subject, category
                    )
                except (OSError, ValueError, httpx.HTTPError, httpx.InvalidURL):
                    continue
                for url in candidates:
                    if url in seen:
                        continue
                    if len(seen) >= 4:
                        return None
                    seen.add(url)
                    try:
                        data = await _fetch(url, image=True)
                        if data and await asyncio.to_thread(_usable, *data):
                            title = f"{subject} · {urlsplit(page).hostname}"
                            return {"title": title[:140], "url": url, "source": page}
                    except (
                        OSError,
                        ValueError,
                        httpx.HTTPError,
                        httpx.InvalidURL,
                        SyntaxError,
                        Image.DecompressionBombError,
                    ):
                        continue
    except TimeoutError:
        pass
    return None
