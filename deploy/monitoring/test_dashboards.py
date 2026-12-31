import unittest
from pathlib import Path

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

    def test_intelligence_distinguishes_retries_and_task_outcomes(self):
        page = dict(dashboards())["intelligence"]
        queries = [query["expr"] for panel in page["panels"] for query in panel["targets"]]
        self.assertIn("sum by(task,provider,model,outcome)(bok_model_requests_total)", queries)
        self.assertIn(
            "sum by(task,provider,model,outcome,reason)(bok_model_attempts_total)", queries
        )
        self.assertTrue(
            any('bok_model_attempts_per_request_sum{outcome="success"}' in q for q in queries)
        )
        self.assertTrue(any('bok_model_tokens_total{kind!="cached"}' in q for q in queries))
        for q in queries:
            self.assertNotIn("bok_paired_", q)
            self.assertNotIn("increase(sum", q)

    def test_worker_scrape_matches_the_loopback_service(self):
        root = Path(__file__).parent
        config = (root / "prometheus.yml").read_text()
        service = (root.parent / "parallax-attention.service").read_text()
        port = 18748
        self.assertIn(f"Environment=BOK_WORKER_METRICS_PORT={port}", service.splitlines())
        worker = config.split("  - job_name: bok-worker\n", 1)[1].split("  - job_name:", 1)[0]
        self.assertIn(f"targets: ['127.0.0.1:{port}']", worker)
        self.assertEqual(config.count("credentials_file:"), 1)
        compose = (root / "compose.yaml").read_text()
        self.assertIn("--storage.tsdb.retention.time=365d", compose)
        self.assertIn("--storage.tsdb.retention.size=15GB", compose)
