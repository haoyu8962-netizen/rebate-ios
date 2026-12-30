"""Exercise public metadata / version pairing and all-or-nothing import entirely offline."""
import json
from pathlib import Path
import tempfile
import unittest

import agreements as docs


class AgreementTests(unittest.TestCase):
    def setUp(self):
        self.routes = {}
        for name in docs.TYPES:
            raw = json.dumps({"type": "doc", "content": [
                {"type": "heading", "content": [{"type": "text", "text": name}]},
                {"type": "paragraph", "content": [{"type": "text", "text": "完整正文"}]},
            ]}, ensure_ascii=False)
            self.routes["/v1/agreements/" + name] = {
                "type": name, "version": 3, "article_version": 7, "article_id": name, "text_sha256": docs.digest(raw)
            }
            self.routes[f"/v1/articles/{name}?version=7"] = {
                "article_id": name, "version": 7, "category": "agreement", "body": raw
            }

    def test_current_revision_and_distinct_article_revision(self):
        output = docs.build(self.routes.__getitem__)
        self.assertEqual(docs.verify(output), "published")
        for item in output["documents"]:
            self.assertEqual((item["version"], item["articleVersion"]), (3, 7))
            self.assertEqual(item["blocks"][-1]["text"], "完整正文")

    def test_partial_or_mismatched_data_never_replaces_previous_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bundle.json"
            docs.sync(path, self.routes.__getitem__)
            before = path.read_bytes()
            for key, value in [("version", 8), ("category", "notice"), ("article_id", "other"), ("body", "tampered")]:
                with self.subTest(key=key):
                    row = self.routes["/v1/articles/sdk_list?version=7"]
                    saved = row[key]
                    row[key] = value
                    with self.assertRaises(ValueError):
                        docs.sync(path, self.routes.__getitem__)
                    self.assertEqual(before, path.read_bytes())
                    row[key] = saved
            self.routes.pop("/v1/agreements/collect_list")
            with self.assertRaises(KeyError):
                docs.sync(path, self.routes.__getitem__)
            self.assertEqual(before, path.read_bytes())

    def test_reject_wrong_agreement_or_duplicate(self):
        result = docs.build(self.routes.__getitem__)
        result["documents"][0] = result["documents"][1]
        with self.assertRaises(ValueError):
            docs.verify(result)
        self.routes["/v1/agreements/privacy"]["type"] = "agreement"
        with self.assertRaises(ValueError):
            docs.build(self.routes.__getitem__)

    def test_reject_incomplete_rich_text(self):
        for node in [{"type": "image"}, {"type": "html"}, {"type": "unknown"}, {"type": "text", "text": "lonely"}]:
            with self.assertRaises(ValueError):
                docs.render(json.dumps({"type": "doc", "content": [node]}))
        invalid = {"type": "text", "text": "link", "marks": [{"type": "link", "attrs": {"href": "javascript:;"}}]}
        with self.assertRaises(ValueError):
            docs.render(json.dumps({"type": "doc", "content": [{"type": "paragraph", "content": [invalid]}]}))

    def test_edited_paragraph_rejected_even_if_digest_unchanged(self):
        result = docs.build(self.routes.__getitem__)
        result["documents"][0]["blocks"][0]["text"] = "changed"
        with self.assertRaises(ValueError):
            docs.verify(result)

    def test_list_numbers_breaks_and_link_targets_are_preserved_as_text(self):
        link = {"type": "text", "text": "正文", "marks": [{"type": "link", "attrs": {"href": "https://example.org"}}]}
        para = {"type": "paragraph", "content": [link, {"type": "hardBreak"}, {"type": "text", "text": "第二行"}]}
        node = {"type": "orderedList", "attrs": {"start": 3}, "content": [{"type": "listItem", "content": [para]}]}
        result = docs.render(json.dumps({"type": "doc", "content": [node]}))
        self.assertEqual(result, [{"style": "item", "text": "3. 正文（https://example.org）\n第二行"}])

    def test_bundled_file_parses(self):
        self.assertIn(docs.check(), ("review_draft", "published"))


if __name__ == "__main__":
    unittest.main()
