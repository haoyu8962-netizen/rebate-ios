"""Check internal review import with small, local fixtures only."""
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import tempfile
from unittest import TestCase, main
from unittest.mock import patch
from zipfile import ZipFile

import agreements
import import_review as review


def document(kind):
    body = []

    def add(style, text):
        body.append(f'<w:p><w:pPr><w:pStyle w:val="{style}"/></w:pPr><w:r><w:t>{text}</w:t></w:r></w:p>')

    add("Title", "凑狸" + agreements.TYPES[kind])
    add("Meta", "送审稿　　生效日期 尚未确定")
    for chapter in range(1, 13 if kind == "privacy" else 12):
        add("Heading1", f"第{chapter}章")
        add("Normal", f"{kind}-{chapter}")
        if chapter == 3:
            body.append("<w:tbl>")
            for pair in [("类别", "用途"), ("订单信息", "核对订单")]:
                body.append("<w:tr>" + "".join(
                    f"<w:tc><w:p><w:r><w:t>{value}</w:t></w:r></w:p></w:tc>" for value in pair
                ) + "</w:tr>")
            body.append("</w:tbl>")
        if chapter == 6:
            body.append('<w:p><w:hyperlink r:id="a"><w:r><w:t>说明</w:t></w:r></w:hyperlink></w:p>')
    stream = BytesIO()
    with ZipFile(stream, "w") as doc:
        doc.writestr("word/document.xml", (
            f'<w:document xmlns:w="{review.W[1:-1]}" xmlns:r="{review.R[1:-1]}">'
            '<w:body>' + "".join(body) + '</w:body></w:document>'
        ))
        doc.writestr("word/_rels/document.xml.rels", '<links><link Id="a" Target="https://example.com/info"/></links>')
    return stream.getvalue()


class ReviewTests(TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.source = Path(directory.name) / "draft.zip"
        self.output = self.source.with_suffix(".json")
        self.files = {k + ".docx": document(k) for k in review.REVIEW}
        hashes = {Path(k).stem: (k, sha256(v).hexdigest()) for k, v in self.files.items()}
        overrides = patch.object(review, "REVIEW", hashes)
        overrides.start()
        self.addCleanup(overrides.stop)
        self.write_archive()

    def write_archive(self):
        with ZipFile(self.source, "w") as archive:
            for key, data in self.files.items():
                archive.writestr("送审包/" + key, data)
            archive.writestr("内部说明.html", "不公开")

    def test_only_source_documents_and_correct_chapters_are_included(self):
        counts = review.import_draft(self.source, self.output, write=True)
        self.assertEqual(counts, review.import_draft(self.source, self.output))
        data = json.loads(self.output.read_bytes())
        self.assertEqual(agreements.verify(data), "review_draft")
        self.assertNotIn("不公开", self.output.read_text())
        self.assertEqual(data["draftEdition"], review.DRAFT)
        items = {doc["type"]: [b["text"] for b in doc["blocks"]] for doc in data["documents"]}
        self.assertIn("用途\n核对订单", items["collect_list"])
        self.assertIn("说明\nhttps://example.com/info", items["sdk_list"])
        for name, chapters in {"collect_list": [3, 4, 5], "sdk_list": [6]}.items():
            self.assertEqual([s for s in items[name] if s.startswith("privacy-")], [f"privacy-{i}" for i in chapters])
        self.assertIn("agreement-11", items["agreement"])
        self.assertIn("privacy-12", items["privacy"])

    def test_modified_duplicate_and_missing_document_never_overwrite(self):
        review.import_draft(self.source, self.output, write=True)
        before = self.output.read_bytes()
        original = self.files.copy()
        for change in ("missing", "duplicate", "modified"):
            self.files = original.copy()
            if change == "missing":
                self.files.pop("privacy.docx")
            elif change == "duplicate":
                self.files["副本/privacy.docx"] = self.files["privacy.docx"]
            else:
                self.files["privacy.docx"] += b"changed"
            self.write_archive()
            with self.subTest(change=change), self.assertRaises(ValueError):
                review.import_draft(self.source, self.output, write=True)
            self.assertEqual(before, self.output.read_bytes())

    def test_published_bundle_is_protected(self):
        data = review.build(self.source)
        data["status"] = "published"
        del data["draftEdition"]
        raw = json.dumps({"type": "doc", "content": [
            {"type": "paragraph", "content": [{"type": "text", "text": "生效正文"}]}
        ]})
        for doc in data["documents"]:
            doc.update(articleID=doc["type"], articleVersion=1, sourceBody=raw,
                       textSHA256=agreements.digest(raw), blocks=agreements.render(raw))
        self.assertEqual(agreements.verify(data), "published")
        self.output.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, "不能用送审稿"):
            review.import_draft(self.source, self.output, write=True)
        self.assertEqual(data, json.loads(self.output.read_bytes()))


if __name__ == "__main__":
    main()
