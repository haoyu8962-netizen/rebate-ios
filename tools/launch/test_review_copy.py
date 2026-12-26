"""The exported inventory and the public-submission check must cover the same keys."""
from pathlib import Path
import json
import tempfile
import unittest

import check
import review_copy


class ReviewCopyTests(unittest.TestCase):
    def test_same_sensitive_keys_and_complete_paths(self):
        data = review_copy.inventory()
        files = list(check.draft_sources())
        keys = {key for _, text in files for key in check.LEGAL_TEXT.findall(text)}
        primary = {r["key"] for r in data["rows"] if r["section"] == "优先核对"}
        self.assertEqual(keys, primary)
        self.assertEqual(len(keys), data["priorityCount"])
        self.assertEqual(len(files), len(data["files"]))
        self.assertEqual(len(data["rows"]), len({r["id"] for r in data["rows"]}))
        for r in data["rows"]:
            path, line = r["source"].rsplit("#", 1)
            self.assertTrue((check.ROOT / path).is_file())
            self.assertLessEqual(1, int(line))

    def test_no_html_interpretation_from_copy(self):
        source = check.ROOT / "App/Sources/Test.swift"
        sample = ' // "privacy.ignored": "ignored",\n"privacy.test":\n  "A\\n</p><script>text</script>",'
        entries = list(review_copy.extract(source, sample))
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["value"], "A\n</p><script>text</script>")
        content = review_copy.make_html({"rows": entries, "version": "test", "priorityCount": 1, "files": []})
        self.assertIn("A\n&lt;/p&gt;&lt;script&gt;text", content)
        self.assertNotIn("<script>text", content)
        self.assertNotIn("@@", content)

    def test_exports_deterministically_and_keeps_local_review_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp)
            data = review_copy.export(dest)
            self.assertEqual(data, json.loads((dest / "copy.json").read_text(encoding="utf-8")))
            self.assertEqual(data, review_copy.inventory())
            content = (dest / "index.html").read_text(encoding="utf-8")
            self.assertEqual(len(data["rows"]), content.count("<article "))
            self.assertIn("connect-src 'none'", content)
            self.assertIn(data["version"], content)
            self.assertNotIn("<script src=", content)


if __name__ == "__main__":
    unittest.main()
