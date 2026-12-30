import json
from pathlib import Path
import tempfile
from unittest import TestCase

import agreements
import production


class ProductionSnapshotTests(TestCase):
    def setUp(self):
        self.config = {
            "h5_base_url": "https://h5.couliapp.com", "features": {
                "flags": {"agent.entry.visible": True}, "search_status": {"jd": "on", "taobao": "off"},
                "platform_status": {"jd": "on"},
            }, "legal": {"privacy": {"version": 2, "min_version": 1}, "agreement": {"version": 2}},
            "bridge_origins": {"jws": "never bundled"}, "help_links": {"sample": "not needed"},
        }
        self.routes = {"/v1/config": self.config}
        for kind in agreements.TYPES:
            body = json.dumps({"type": "doc", "content": [
                {"type": "paragraph", "content": [{"type": "text", "text": "article " + kind}]},
            ]})
            self.routes[f"/v1/agreements/{kind}"] = {
                "type": kind, "version": 2, "article_version": 3, "article_id": kind,
                "text_sha256": agreements.digest(body),
            }
            self.routes[f"/v1/articles/{kind}?version=3"] = {
                "article_id": kind, "category": "agreement", "version": 3, "body": body,
            }

    def test_atomic_snapshot_whitelists_fields_and_keeps_offline_data_if_a_later_fetch_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "switches.json"
            snapshot = production.sync(path, self.routes.__getitem__)
            self.assertEqual(production.read(path), {
                **production.identity(), "searchStatus": {"jd": "on", "taobao": "off"}
            })
            for candidate in [
                {}, {**self.config, "h5_base_url": "https://staging.example.test"},
                {**self.config, "h5_base_url": "https://h5.couliapp.com.another.example.test/"},
                *[{**self.config, "features": {"search_status": raw}} for raw in [
                    {}, {"other": "on"}, {"jd": True}, {"jd": 1}, {"jd": "on", "vip": ""}, None
                ]],
            ]:
                with self.assertRaises(ValueError):
                    production.sync(path, lambda _key: candidate)
                self.assertEqual(production.read(path), snapshot)
            with self.assertRaises(TimeoutError):
                production.sync(path, lambda _key: self.fail_read())
            self.assertEqual(production.read(path), snapshot)
            self.assertEqual(list(path.parent.iterdir()), [path])

    @staticmethod
    def fail_read():
        raise TimeoutError()

    def test_environment_version_build_and_extra_fields_are_not_interchangeable(self):
        snapshot = production.build(self.config)
        for key, value in [
            ("source", "test"), ("format", True), ("format", 2), ("appVersion", "wrong"),
            ("build", "wrong"), ("agent", {}), ("legal", {}), ("bridge_origins", {}),
        ]:
            with self.assertRaises(ValueError):
                production.validate({**snapshot, key: value})

    def test_verify_current_legal_text_version_and_settings(self):
        with tempfile.TemporaryDirectory() as tmp:
            snapshot = Path(tmp) / "snapshot.json"
            docs = Path(tmp) / "docs.json"
            fetch = self.routes.__getitem__
            production.sync(snapshot, fetch)
            agreements.sync(docs, fetch)
            production.verify(fetch, snapshot, docs)
            self.config["features"]["search_status"]["jd"] = "off"
            with self.assertRaises(ValueError):
                production.verify(fetch, snapshot, docs)
            self.config["features"]["search_status"]["jd"] = "on"
            self.config["legal"]["privacy"]["min_version"] = 3
            with self.assertRaises(ValueError):
                production.verify(fetch, snapshot, docs)
            self.config["legal"]["privacy"]["min_version"] = 1
            self.config["legal"]["agreement"]["version"] = 3
            with self.assertRaises(ValueError):
                production.verify(fetch, snapshot, docs)
            self.config["legal"]["agreement"]["version"] = 2
            self.routes["/v1/agreements/sdk_list"]["version"] = 4
            with self.assertRaises(ValueError):
                production.verify(fetch, snapshot, docs)
