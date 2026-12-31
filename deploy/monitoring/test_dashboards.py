import unittest

from dashboards import PAGES, dashboards


class Dashboards(unittest.TestCase):
    def test_provisioned_navigation_and_layout(self):
        pages = dict(dashboards())
        self.assertEqual(set(pages), set(PAGES))
        for slug, page in pages.items():
            self.assertEqual(page["uid"], "bok-" + slug)
            self.assertEqual(
                {link["url"] for link in page["links"]},
                {"/d/bok-" + name for name in pages if name != slug},
            )
            cells = set()
            for panel in page["panels"]:
                self.assertTrue(panel["targets"])
                pos = panel["gridPos"]
                for x in range(pos["x"], pos["x"] + pos["w"]):
                    for y in range(pos["y"], pos["y"] + pos["h"]):
                        self.assertLess(x, 24)
                        self.assertNotIn((x, y), cells)
                        cells.add((x, y))
