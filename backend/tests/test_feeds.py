import unittest

from knewsd import feeds

RSS = b"""<?xml version="1.0"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"
     xmlns:media="http://search.yahoo.com/mrss/" xmlns:dc="http://purl.org/dc/elements/1.1/">
 <channel>
  <title>LWN &amp; friends</title>
  <link>https://lwn.net/</link>
  <item>
   <title>Kernel news &amp; patches</title>
   <link>/Articles/1</link>
   <guid isPermaLink="false">tag:lwn,2026:1</guid>
   <pubDate>Tue, 10 Nov 2026 14:30:00 +0000</pubDate>
   <dc:creator>Jonathan Corbet</dc:creator>
   <description>&lt;p&gt;Short &lt;b&gt;teaser&lt;/b&gt;.&lt;/p&gt;</description>
   <content:encoded>&lt;p&gt;Full body text.&lt;/p&gt;&lt;img src="/img/a.png"/&gt;</content:encoded>
   <media:thumbnail url="/img/thumb.jpg"/>
  </item>
 </channel>
</rss>"""

ATOM = b"""<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
 <title>Planet KDE</title>
 <link rel="alternate" href="https://planet.kde.org/"/>
 <entry>
  <title>Plasma 6.7 released</title>
  <id>urn:uuid:abc</id>
  <link rel="alternate" href="https://kde.org/announcements/6.7"/>
  <updated>2026-11-09T08:00:00Z</updated>
  <author><name>KDE Promo</name></author>
  <summary type="html">&lt;p&gt;Plasma 6.7 is here.&lt;/p&gt;</summary>
  <content type="html">&lt;div&gt;&lt;p&gt;Long form text of the announcement.&lt;/p&gt;&lt;/div&gt;</content>
 </entry>
</feed>"""

JSONFEED = b"""{"version":"https://jsonfeed.org/version/1.1","title":"JSON News",
"home_page_url":"https://example.org","items":[{"id":"1","url":"/a/1","title":"Hi",
"content_html":"<p>body</p>","date_published":"2026-11-01T10:00:00Z",
"image":"https://example.org/i.png"}]}"""

OPML = """<?xml version="1.0"?><opml version="2.0"><body>
<outline text="Tech">
  <outline text="LWN" type="rss" xmlUrl="https://lwn.net/headlines/rss"/>
</outline>
<outline text="Phoronix" type="rss" xmlUrl="https://phoronix.com/rss.php"/>
</body></opml>"""


class FeedIconTests(unittest.TestCase):
    def test_rss_image_url(self):
        data = b"""<rss version="2.0"><channel><title>T</title>
        <image><url>/logo.png</url><title>T</title></image>
        <item><title>a</title><link>https://e.org/a</link></item></channel></rss>"""
        parsed = feeds.parse_feed(data, "https://e.org/feed.xml")
        self.assertEqual(parsed["icon"], "https://e.org/logo.png")

    def test_atom_icon_and_logo(self):
        data = b"""<feed xmlns="http://www.w3.org/2005/Atom"><title>A</title>
        <icon>/i.png</icon><entry><title>x</title><id>1</id></entry></feed>"""
        parsed = feeds.parse_feed(data, "https://e.org/atom.xml")
        self.assertEqual(parsed["icon"], "https://e.org/i.png")

    def test_json_feed_icon(self):
        data = b'{"version":"https://jsonfeed.org/version/1.1","title":"J","icon":"https://e.org/j.png","items":[]}'
        parsed = feeds.parse_feed(data, "https://e.org/feed.json")
        self.assertEqual(parsed["icon"], "https://e.org/j.png")

    def test_missing_icon_is_empty(self):
        parsed = feeds.parse_feed(ATOM, "https://planet.kde.org/")
        self.assertEqual(parsed["icon"], "")


class FeedParseTests(unittest.TestCase):
    def test_rss2(self):
        parsed = feeds.parse_feed(RSS, "https://lwn.net/headlines/rss")
        self.assertEqual(parsed["title"], "LWN & friends")
        self.assertEqual(parsed["site"], "https://lwn.net/")
        entry = parsed["entries"][0]
        self.assertEqual(entry["guid"], "tag:lwn,2026:1")
        self.assertEqual(entry["url"], "https://lwn.net/Articles/1")
        self.assertEqual(entry["author"], "Jonathan Corbet")
        self.assertEqual(entry["title"], "Kernel news & patches")
        self.assertIn("teaser", entry["summary"])
        self.assertIn("Full body text", entry["content"])
        self.assertEqual(entry["image"], "https://lwn.net/img/thumb.jpg")
        self.assertEqual(int(entry["published"]), 1794321000)

    def test_atom(self):
        parsed = feeds.parse_feed(ATOM, "https://planet.kde.org/atom.xml")
        self.assertEqual(parsed["title"], "Planet KDE")
        self.assertEqual(parsed["site"], "https://planet.kde.org/")
        entry = parsed["entries"][0]
        self.assertEqual(entry["guid"], "urn:uuid:abc")
        self.assertEqual(entry["url"], "https://kde.org/announcements/6.7")
        self.assertEqual(entry["author"], "KDE Promo")
        self.assertIn("Long form text", entry["content"])
        self.assertEqual(int(entry["published"]), 1794211200)

    def test_json_feed(self):
        parsed = feeds.parse_feed(JSONFEED, "https://example.org/feed.json")
        self.assertEqual(parsed["title"], "JSON News")
        self.assertEqual(parsed["entries"][0]["url"], "https://example.org/a/1")
        self.assertEqual(parsed["entries"][0]["image"], "https://example.org/i.png")

    def test_rejects_html(self):
        with self.assertRaises(ValueError):
            feeds.parse_feed(b"<!doctype html><html><body>nope</body></html>", "https://x")

    def test_date_formats(self):
        self.assertEqual(int(feeds.parse_date("Tue, 10 Nov 2026 14:30:00 +0000")), 1794321000)
        self.assertEqual(int(feeds.parse_date("2026-11-10T14:30:00Z")), 1794321000)
        self.assertEqual(feeds.parse_date("garbage"), 0.0)

    def test_discovery_prefers_alternate_link(self):
        page = ('<html><head><link rel="alternate" type="application/rss+xml" '
                'href="/feeds/main.xml"></head><body></body></html>')
        candidates = feeds.discover_feed_urls(page, "https://example.org/blog/post")
        self.assertEqual(candidates[0], "https://example.org/feeds/main.xml")
        self.assertIn("https://example.org/feed", candidates)

    def test_opml_roundtrip(self):
        parsed = feeds.parse_opml(OPML)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0]["folder"], "Tech")
        self.assertEqual(parsed[0]["title"], "LWN")
        xml = feeds.build_opml([
            {"url": "https://a", "title": "A", "folder": "Tech", "site": ""},
            {"url": "https://b", "title": "B", "folder": "", "site": ""},
        ])
        again = feeds.parse_opml(xml)
        self.assertEqual({e["url"] for e in again}, {"https://a", "https://b"})
        self.assertEqual({e["url"]: e["folder"] for e in again}["https://a"], "Tech")


class XhtmlContentTests(unittest.TestCase):
    def test_atom_xhtml_content_keeps_its_markup(self):
        parsed = feeds.parse_feed(
            b'<feed xmlns="http://www.w3.org/2005/Atom"><title>t</title><entry><id>1</id>'
            b'<title>e</title><content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">'
            b'<p>Body <b>text</b></p><br/></div></content></entry></feed>', "http://x/")
        self.assertEqual(parsed["entries"][0]["content"],
                         "<div><p>Body <b>text</b></p><br></div>")


if __name__ == "__main__":
    unittest.main()


class FaviconTests(unittest.TestCase):
    """Icons must be discovered the way a browser does it, or the widget shows the wrong logo."""

    def test_declared_icons_beat_the_fallback_and_raster_wins(self):
        from knewsd import fetch
        html = (
            "<html><head>"
            "<link rel=icon href=/small.png sizes=32x32>"
            "<link rel=\"shortcut icon\" type=\"image/svg+xml\" href=\"logo.svg\" sizes=\"any\">"
            "<link rel=\"apple-touch-icon\" href=\"touch.png\">"
            "</head></html>"
        )
        links = fetch._icon_links(html, "https://example.com/blog/")
        # The largest raster first; QtSvg drops constructs browsers accept, so SVG is the fallback.
        self.assertEqual(links[0], "https://example.com/blog/touch.png")
        self.assertEqual(links[1], "https://example.com/small.png")
        self.assertEqual(links[-1], "https://example.com/blog/logo.svg")

    def test_svg_quoted_url_is_normalized(self):
        from knewsd import fetch
        blob = b'<svg xmlns="http://www.w3.org/2000/svg"><rect fill="url(\'#g\')"/></svg>'
        fixed = fetch.normalize_svg(blob)
        self.assertIn(b'url(#g)', fixed)
        self.assertNotIn(b"url('#g')", fixed)
        # A payload with no paint server is untouched.
        plain = b"<svg xmlns='http://www.w3.org/2000/svg'></svg>"
        self.assertIs(fetch.normalize_svg(plain), plain)

    def test_base_href_and_unquoted_attributes(self):
        from knewsd import fetch
        html = '<html><head><base href="https://cdn.example/i/">' \
               '<link rel=icon href=app.png></head></html>'
        self.assertEqual(fetch._icon_links(html, "https://example.com/"),
                         ["https://cdn.example/i/app.png"])

    def test_ico_is_accepted(self):
        from knewsd import fetch
        ico = b"\x00\x00\x01\x00" + b"\x00" * 40
        self.assertEqual(fetch._sniff_ext(ico, "application/octet-stream"), ".ico")
        self.assertEqual(fetch._sniff_ext(b"\x00" * 40, "image/x-icon"), ".ico")

    def test_svg_served_as_text_is_sniffed(self):
        from knewsd import fetch
        svg = b'<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"></svg>'
        self.assertEqual(fetch._sniff_ext(svg, "text/plain"), ".svg")
