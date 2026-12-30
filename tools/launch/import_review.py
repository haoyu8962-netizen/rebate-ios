#!/usr/bin/env python3
"""Reproduce the *internal* notices from the two reviewed source files without executing attachments.

This utility cannot promote a document or overwrite a published bundle. Use agreements.py --sync
for the public version after publication. The working draft edition is separate from a legal version.
"""
from argparse import ArgumentParser
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from agreements import LIMIT, RESOURCE, TYPES, require, verify


REVIEW = {
    "privacy": ("凑狸隐私政策（送审稿）.docx", "2ecbea3459c72be11181f183d6b1e4e8a8f526f573f1359f0f829418420a3e71"),
    "agreement": ("凑狸用户协议（送审稿）.docx", "3bf854dc6d8135e2d0604e510e8c05196e38568e67a52d4b1aa666244810e166"),
}
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
SECTIONS = {"collect_list": (3, 4, 5), "sdk_list": (6,)}
DRAFT = 2


def extract(archive, name, fingerprint):
    matches = [info for info in archive.infolist() if Path(info.filename).name == name]
    require(len(matches) == 1 and 0 < matches[0].file_size <= LIMIT, "送审资料缺失、重复或超限")
    data = archive.read(matches[0])
    require(sha256(data).hexdigest() == fingerprint, "送审资料与核过的版本不一致")
    return data


def paragraph(node, links):
    style = node.find(W + "pPr/" + W + "pStyle")
    kind = style.get(W + "val") if style is not None else "Normal"
    text = "".join(t.text or "" for t in node.iter(W + "t")).strip()
    targets = []
    for ref in node.iter(W + "hyperlink"):
        target = links.get(ref.get(R + "id"), "")
        label = "".join(t.text or "" for t in ref.iter(W + "t"))
        if target == "mailto:" + label or ref.get(W + "anchor"):
            continue
        require(target.startswith("https://") and label, "包含未核对的政策链接")
        targets.append({"style": "item", "role": "field", "text": label + "\n" + target})
    style = "heading" if kind in ("Title", "Heading1", "Heading2") else "paragraph"
    if kind == "Meta":
        text = text.replace("　　", "\n")
    block = {"style": style, "text": text}
    roles = {"Title": "title", "Meta": "metadata", "Heading1": "chapter", "Heading2": "topic"}
    if kind in roles:
        block["role"] = roles[kind]
    return kind, [block, *targets]


def rows(table):
    cells = [["".join(t.text or "" for t in c.iter(W + "t")).strip() for c in row.findall(W + "tc")]
             for row in table.findall(W + "tr")]
    require(len(cells) > 1 and len(cells[0]) >= 2, "清单缺少表头")
    labels = cells[0]
    for row in cells[1:]:
        require(len(row) == len(labels) and all(row), "清单列缺失")
        yield {"style": "heading", "role": "topic", "text": row[0]}
        for title, content in zip(labels[1:], row[1:]):
            yield {"style": "item", "role": "field", "text": title + "\n" + content}


def parse(data, kind):
    with ZipFile(BytesIO(data)) as doc:
        root = ET.fromstring(doc.read("word/document.xml")).find(W + "body")
        links = {r.get("Id"): r.get("Target") for r in ET.fromstring(doc.read("word/_rels/document.xml.rels"))}
    parts = [[]]
    for node in root:
        if node.tag == W + "p":
            style, fields = paragraph(node, links)
            if style == "Heading1":
                parts.append([])
            parts[-1].extend(f for f in fields if f["text"])
        elif node.tag == W + "tbl":
            parts[-1].extend(rows(node))
        else:
            require(node.tag == W + "sectPr", "存在不能识别的协议段落")
    require(len(parts) == (13 if kind == "privacy" else 12), "协议章节数量不一致")
    require(parts[0][0]["text"] == "凑狸" + TYPES[kind] and "生效日期 尚未确定" in parts[0][1]["text"],
            "请核对送审稿标题和日期")
    return parts


def build(source):
    with ZipFile(source) as archive:
        docs = {k: parse(extract(archive, *pair), k) for k, pair in REVIEW.items()}
    privacy = docs["privacy"]
    result = {"format": 1, "status": "review_draft", "draftEdition": DRAFT, "documents": []}
    for kind, title in TYPES.items():
        if kind in docs:
            blocks = [b for chapter in docs[kind] for b in chapter]
        else:
            blocks = [privacy[0][1], *[b for i in SECTIONS[kind] for b in privacy[i]]]
        result["documents"].append({"type": kind, "title": title, "version": DRAFT, "blocks": blocks})
    verify(result)
    return result


def import_draft(source, destination=RESOURCE, write=False):
    draft = build(source)
    encoded = (json.dumps(draft, ensure_ascii=False, indent=2) + "\n").encode()
    require(len(encoded) <= LIMIT, "协议过长")
    if write:
        if destination.exists():
            require(verify(json.loads(destination.read_bytes())) == "review_draft", "不能用送审稿替换已发布正文")
        with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as tmp:
            path = Path(tmp.name)
            try:
                tmp.write(encoded)
                tmp.flush()
                os.fsync(tmp.fileno())
                tmp.close()
                path.replace(destination)
            finally:
                path.unlink(missing_ok=True)
    require(destination.read_bytes() == encoded, "本地稿和本次送审包不一致")
    return {d["type"]: len(d["blocks"]) for d in draft["documents"]}


if __name__ == "__main__":
    cli = ArgumentParser(description=__doc__)
    cli.add_argument("package", type=Path)
    cli.add_argument("--write-review", action="store_true")
    args = cli.parse_args()
    print(import_draft(args.package, write=args.write_review))
