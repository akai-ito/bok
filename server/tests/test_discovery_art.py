"""Publisher previews use only scripted DNS and HTTP, including on error paths."""

import asyncio
import io
import socket
from copy import deepcopy

import httpx
import pytest
from PIL import Image

from parallax import discovery_art as art
from parallax.discovery_context import topic_key

PAGE = "https://press.example.org/books/paper-wheels"
CDN = "https://images.example.org"
TOPIC = "Paper Wheels"


def entry(**meta):
    return {
        "kind": "discovery",
        "id": topic_key("book", TOPIC),
        "meta": {
            "topic": TOPIC,
            "why": "A private reason",
            "link": PAGE,
            "discovery": {"images": [], "origins": ["private"], "references": []},
            **meta,
        },
    }


def png(size=(450, 720), blank=False):
    picture = Image.new("RGB", size, "white")
    if not blank:
        picture.paste("blue", (0, 0, size[0], size[1] // 2))
    buf = io.BytesIO()
    picture.save(buf, "PNG")
    return buf.getvalue()


@pytest.fixture(autouse=True)
async def web(monkeypatch):
    routes, calls, dns = {}, [], {}

    async def resolve(host, port, **kwargs):
        assert port == 443 and host.endswith(".")
        addresses = dns.get(host[:-1], ["1.1.1.1"])
        return [(0, socket.SOCK_STREAM, 0, "", (ip, port)) for ip in addresses]

    async def handle(transport, request):
        host = request.headers["Host"]
        assert request.url.host == "1.1.1.1"
        assert request.extensions["sni_hostname"] == host
        assert request.method == "GET"
        assert set(request.headers) == {"host", "accept", "accept-encoding"}
        url = str(request.url.copy_with(host=host))
        calls.append(url)
        if url not in routes:
            pytest.fail(f"Unexpected public request to {url}")
        body = routes[url]
        if isinstance(body, Exception):
            raise body
        if isinstance(body, httpx.Response):
            return body
        mime = "image/png" if isinstance(body, bytes) else "text/html; charset=UTF-8"
        if isinstance(body, str):
            body = body.encode()
        return httpx.Response(200, headers={"Content-Type": mime}, stream=httpx.ByteStream(body))

    monkeypatch.setattr(asyncio.get_running_loop(), "getaddrinfo", resolve)
    monkeypatch.setattr(httpx.AsyncHTTPTransport, "handle_async_request", handle)
    return routes, calls, dns


async def test_book_cover_precedes_generic_share_card_and_preserves_credit(web):
    routes, calls, _ = web
    routes[PAGE] = """
        <head><meta property="og:image" content="/social.jpg"></head>
        <body><img src="banner.jpg">
        <img alt="Paper Wheels book cover" src="//images.example.org/427.png?w=800&amp;fit=crop">
    """
    photo = CDN + "/427.png?w=800&fit=crop"
    routes[photo] = png()
    row = entry()
    before = deepcopy(row)
    assert await art.publisher_art(row) == {
        "title": "Paper Wheels · press.example.org",
        "url": photo,
        "source": PAGE,
    }
    assert calls == [PAGE, photo]
    assert row == before


async def test_relevant_checked_reference_can_supply_saved_picture(web):
    routes, calls, _ = web
    guide = "https://museum.example.org/exhibition"
    routes[PAGE] = httpx.ReadTimeout("Timed out")
    routes[guide] = """
        <title>Papér Wheels — a print exhibition</title>
        <META content="/art.png" name="twitter:image:src">
    """
    photo = "https://museum.example.org/art.png"
    routes[photo] = png((1200, 630))
    row = entry(category="book") | {"kind": "saved"}
    row["meta"]["discovery"]["references"] = [{"url": PAGE}, {"url": guide}]
    picture = await art.publisher_art(row)
    assert picture["source"] == guide and picture["url"] == photo
    assert calls == [PAGE, guide, photo]


async def test_relative_og_image_and_exact_filename_without_id(web):
    routes, calls, _ = web
    routes[PAGE] = """
        <meta property="og:image:secure_url" content="cover.png">
        <img alt="Paper Wheels" width="1" height="1px" src="/clear.png">
        <img src="/paper-wheels-headshot.jpg">
    """
    photo = "https://press.example.org/books/cover.png"
    routes[photo] = png()
    row = entry()
    del row["id"]
    assert (await art.publisher_art(row, category="book"))["url"] == photo
    assert calls == [PAGE, photo]


async def test_company_can_use_its_own_mark_but_never_a_sponsor_logo(web):
    routes, calls, _ = web
    page = "https://paperwheels.example.org/"
    routes[page] = """
        <img alt="Sponsor logo" src="/sponsor-logo.png">
        <img src="/logo.png">
    """
    routes[page + "logo.png"] = png((512, 512))
    row = entry(link=page)
    assert not await art.publisher_art(row, "book")
    assert (await art.publisher_art(row, "company"))["url"] == page + "logo.png"
    assert calls == [page, page, page + "logo.png"]


@pytest.mark.parametrize(
    "meta",
    [
        {"restricted": True},
        {"reading": "hidden"},
        {"state": "dismissed"},
        {"discovery": None},
        {"discovery": {"images": [{"url": CDN + "/art.png"}]}},
        {"link": PAGE + "?token=private"},
        {"link": "https://user:password@press.example.org/"},
        {"link": "http://press.example.org/"},
        {"link": "https://localhost.local/"},
        {"link": "https://127.0.0.1/"},
        {"link": "https://[::1]/"},
    ],
)
async def test_excluded_entries_do_not_start_requests(web, meta):
    assert await art.publisher_art(entry(**meta)) is None
    assert web[1] == []


async def test_unrelated_title_and_images_in_page_body_are_not_evidence(web):
    routes, calls, _ = web
    routes[PAGE] = """
        <title>Party ideas</title><meta property="og:image" content="/party.png">
        <body><meta property="og:title" content="Art"><img alt="Art" src="/art.png">
    """
    assert not await art.publisher_art(entry(topic="Art"))
    assert calls == [PAGE]


async def test_no_tracking_pixels_private_hosts_default_logos_or_signed_links(web):
    routes, calls, _ = web
    urls = [
        "https://pixel.example.org/view",
        "https://example.org/%74rack/record",
        "https://images.home/img.png",
        "https://images.lan/img.png",
        "https://example.org:80/i",
        "https://images.example.org:8080/i",
        "https://host.ts.net/img.jpg",
        "//images.example.org/photo?utm_source=",
        "//images.example.org/photo?signature=test",
        "/default.png",
        "/logo.png",
        "/favicon.ico",
        "/placeholder.png",
        "/sprite.png",
        "/bad.svg",
        "data:image/png;base64,abc",
        "file:///art",
        "javascript:void(0)",
    ]
    routes[PAGE] = "".join(f'<meta property="og:image" content="{url}">' for url in urls)
    assert not await art.publisher_art(entry())
    assert calls == [PAGE]


@pytest.mark.parametrize(
    "address",
    [
        "127.0.0.1",
        "10.0.0.1",
        "169.254.169.254",
        "100.64.0.1",
        "224.0.0.1",
        "::1",
        "fe80::1",
        "fec0::1",
        "::ffff:127.0.0.1",
        "64:ff9b::7f00:1",
    ],
)
async def test_mixed_public_and_non_public_dns_never_connects(web, address):
    routes, calls, dns = web
    routes[PAGE] = f'<meta property="og:image" content="{CDN}/art.png">'
    dns["images.example.org"] = ["1.1.1.1", address]
    assert not await art.publisher_art(entry())
    assert calls == [PAGE]
    dns["press.example.org"] = [address]
    assert not await art.publisher_art(entry())
    assert calls == [PAGE]


async def test_no_redirects_and_decode_a_real_image_before_accepting(web):
    routes, calls, _ = web
    routes[PAGE] = "".join(
        f'<meta property="og:image" content="{CDN}/{i}.png">' for i in [1, 1, 2, 3, 4, 5]
    )
    routes[CDN + "/1.png"] = httpx.Response(302, headers={"Location": "https://127.0.0.1/"})
    routes[CDN + "/2.png"] = b"not an image"
    routes[CDN + "/3.png"] = png((24, 24))
    routes[CDN + "/4.png"] = png(blank=True)
    assert not await art.publisher_art(entry())
    assert calls == [PAGE, *(CDN + f"/{i}.png" for i in range(1, 5))]


async def test_strict_media_type_and_byte_limits(web, monkeypatch):
    routes, calls, _ = web
    monkeypatch.setattr(art, "IMAGE_LIMIT", 512)
    routes[PAGE] = """
        <meta property="og:image" content="/wrong">
        <meta property="og:image" content="/large">
    """
    routes["https://press.example.org/wrong"] = "error page"
    routes["https://press.example.org/large"] = png()
    assert not await art.publisher_art(entry())
    assert len(calls) == 3


async def test_page_bytes_capped_before_parsing(web, monkeypatch):
    routes, calls, _ = web
    monkeypatch.setattr(art, "PAGE_LIMIT", 64)
    routes[PAGE] = " " * 64 + '<meta property="og:image" content="/late.png">'
    assert not await art.publisher_art(entry())
    assert calls == [PAGE]


async def test_skips_malformed_and_unrelated_pages_without_following_extra_links(web):
    routes, calls, _ = web
    routes[PAGE] = '<![broken><img src="/wrong.jpg">'
    guide = "https://museum.example.org/guide"
    routes[guide] = '<a href="https://images.example.org/photo">Paper Wheels</a>'
    row = entry()
    row["meta"]["discovery"]["references"] = [{"url": guide}]
    assert not await art.publisher_art(row)
    assert calls == [PAGE, guide]


async def test_responsive_image_can_use_heading_and_available_sizes(web):
    routes, calls, _ = web
    routes[PAGE] = """<h1>Paper Wheels</h1>
        <img alt="Paper Wheels" width="0" height="0" src="placeholder.png"
             data-srcset="small.jpg 160w, medium.jpg 920w, original.jpg 2600w">"""
    url = "https://press.example.org/books/medium.jpg"
    routes[url] = png((186, 265))
    row = entry(category="venue", topic="Paper Wheels")
    picture = await art.publisher_art(row, category="venue")
    assert picture["url"] == url
    assert calls == [PAGE, url]
