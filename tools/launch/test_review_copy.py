"""The exported inventory and the public-submission check must cover the same keys."""
from pathlib import Path
from html import escape
import json
import re
import tempfile
import unittest

import check
import review_copy
import review_policy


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

    def test_paragraphs_in_consent_are_reviewed_as_one_value(self):
        source = check.ROOT / "App/Sources/Agent/AgentDraftTexts.swift"
        sample = ('    "notice": """\n'
                  '    第一段\n\n'
                  '      缩进两格\\n下一行\n'
                  '    """,\n'
                  '    "check": "单独确认",')
        rows = list(review_copy.extract(source, sample))
        self.assertEqual(["notice", "check"], [r["key"] for r in rows])
        self.assertEqual("第一段\n\n  缩进两格\n下一行", rows[0]["value"])
        self.assertTrue(rows[1]["source"].endswith("#6"))
        self.assertNotEqual(rows[0]["id"], list(review_copy.extract(source, sample.replace("下一行", "修订")))[0]["id"])

    def test_second_draft_distinguishes_withdrawal_deletion_and_waiver(self):
        items = {r["key"]: r["value"] for r in review_copy.inventory()["rows"] if r["section"] != "契约对照"}
        for text in ["阿里云内容安全", "通义千问", "190 天", "support@couliapp.com", "不会自动删除"]:
            self.assertIn(text, items["notice"])
        self.assertIn("不会自动删除", items["agent.draft.withdraw.confirm_body"])
        self.assertIn("阿里云", items["realname.consent.item2"])
        self.assertIn("隔离", items["realname.consent.body"])
        self.assertIn("依法须保留", items["deletion.notice.5"])
        self.assertIn("勾选放弃并完成注销", items["deletion.notice.6"])
        self.assertIn("{cooling_days}", items["deletion.notice.2"])
        self.assertIn("{process_workdays}", items["deletion.notice.4"])

    def test_review_guide_matches_each_embedded_block_and_all_links(self):
        bundle = json.loads(check.read("App/Resources/BundledAgreements.json"))
        if bundle.get("status") != "review_draft":
            self.skipTest("本测试只对应第二稿")
        data = review_copy.inventory()
        html = review_policy.render(bundle, data)
        ids = set(re.findall(r' id="([^"]+)"', html))
        self.assertTrue(set(re.findall(r'href="#([^"]+)"', html)).issubset(ids))
        linked = re.findall(r'href="index.html#note-([a-f0-9]+)"', html)
        self.assertGreater(len(linked), 20)
        self.assertTrue(set(linked).issubset({r["id"] for r in data["rows"]}))
        items = {r["key"]: r for r in data["rows"] if r["id"] in linked}
        self.assertEqual("契约对照", items["reverify.id.note"]["section"])
        self.assertEqual("契约对照", items["appeal.form.desc.order"]["section"])
        self.assertEqual("账号与副本", items["appeal.note.banned"]["section"])
        self.assertIn("短信提取码", items["data_copy.detail"]["value"])
        self.assertIn("risk_notice.data_copy_entry", items)
        self.assertEqual(html.count('class="scene"'), len(review_policy.SCENES))
        self.assertEqual(len(linked), len(set(linked)))
        self.assertIn("7 天冷静期", html)
        self.assertIn("15 个工作日内办结", html)
        self.assertNotIn("{cooling_days}", html)
        self.assertNotIn("<script", html)
        for document in bundle["documents"]:
            source = "".join(review_policy.body(document))
            for block in document["blocks"]:
                for line in block["text"].splitlines():
                    self.assertIn(escape(line), source)
        for key in ("draftEdition", "status"):
            with self.assertRaises(ValueError):
                review_policy.render({**bundle, key: None}, data)


    def test_multiple_reviews_are_kept_separate_and_verified(self):
        first = review_copy.row("界面草稿", "search.filter.price", "价格", "A.swift", 1)
        second = review_copy.row("界面草稿", "search.sort.default", "综合", "A.swift", 2)
        data = dict(files=[], rows=[first, second], priorityCount=0, version="new")
        with tempfile.TemporaryDirectory() as tmp:
            paths, expected = [], {}
            for i, rows in enumerate(([first], [first, second])):
                path = Path(tmp) / f"copy{i}.json"
                digest = review_copy.digest(json.dumps([[], rows], ensure_ascii=False, sort_keys=True))
                path.write_text(json.dumps(dict(files=[], rows=rows, version=digest)))
                paths.append(path)
                expected[digest] = [r["id"] for r in rows]
            html = review_copy.make_html(data, previous=[*paths, paths[0]])
            self.assertIn("Object.entries(" + json.dumps(expected) + ")", html)
            self.assertEqual(1, html.count("（1 条）"))
            self.assertEqual(1, html.count("（2 条）"))
            paths[-1].write_text(paths[-1].read_text().replace("A.swift", "B.swift"))
            with self.assertRaisesRegex(ValueError, "版本"):
                review_copy.make_html(data, previous=paths)

    def test_prior_review_keeps_only_unchanged_text_and_source(self):
        original = review_copy.row("界面草稿", "data_copy.a", "查看", "A.swift", 5)
        inventory = {"rows": [dict(original, section="账号与副本", source="A.swift#20")], "version": "new"}
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "copy.json"

            def save(rows):
                raw = json.dumps([[], rows], ensure_ascii=False, sort_keys=True)
                old = dict(files=[], rows=rows, version=review_copy.digest(raw))
                path.write_text(json.dumps(old), encoding="utf-8")

            save([original])
            self.assertEqual([original["id"]], review_copy.compatible_notes(inventory, path)["ids"])
            for changed in [dict(value="修改"), dict(key="data_copy.b"), dict(source="B.swift#5")]:
                save([dict(original, **changed)])
                self.assertEqual([], review_copy.compatible_notes(inventory, path)["ids"])
            save([original, original])
            with self.assertRaisesRegex(ValueError, "重复"):
                review_copy.compatible_notes(inventory, path)
            save([original])
            path.write_text(path.read_text().replace("A.swift", "C.swift"))
            with self.assertRaisesRegex(ValueError, "版本"):
                review_copy.compatible_notes(inventory, path)


if __name__ == "__main__":
    unittest.main()
