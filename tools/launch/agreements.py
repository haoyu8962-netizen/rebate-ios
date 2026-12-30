#!/usr/bin/env python3
"""Build the four offline notices from the public, published production articles.

With no arguments this verifies the local bundle and does not access the network.
Use --sync only after the four public notices have been published. No cookies,
account tokens, or user data are sent. A partial or invalid response cannot
replace the bundle.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from urllib.error import URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener
import uuid


ROOT = Path(__file__).resolve().parents[2]
RESOURCE = ROOT / "App/Resources/BundledAgreements.json"
ORIGIN = "https://api.couliapp.com"
TYPES = {"privacy": "隐私政策", "agreement": "用户协议", "collect_list": "个人信息收集清单", "sdk_list": "第三方 SDK 共享清单"}
LIMIT = 4 * 1024 * 1024


def require(value, message):
    if not value:
        raise ValueError(message)


def positive(value):
    return type(value) is int and 0 < value <= 2147483647


def nonempty(text):
    return isinstance(text, str) and bool(text.strip())


def digest(body):
    return hashlib.sha256(body.encode("utf-8")).hexdigest()


def render(body):
    """Render stored TipTap to inert text. Never execute or fetch embedded content."""
    require(nonempty(body) and len(body.encode("utf-16-le")) <= 400000, "协议正文长度无效")
    root = json.loads(body)
    require(isinstance(root, dict) and root.get("type") == "doc", "协议正文缺少 doc")
    blocks = []

    def children(node):
        items = node.get("content", [])
        require(isinstance(items, list) and all(isinstance(row, dict) for row in items), "协议段落结构无效")
        return items

    def inline(node):
        kind = node.get("type")
        if kind == "hardBreak":
            return "\n"
        require(kind == "text" and isinstance(node.get("text"), str), "存在不能完整转为文字的节点")
        text = node["text"]
        marks = node.get("marks", [])
        require(isinstance(marks, list), "协议格式标记无效")
        for mark in marks:
            require(isinstance(mark, dict) and mark.get("type") in ("bold", "italic", "link"), "不支持的文字格式")
            if mark["type"] == "link":
                attrs = mark.get("attrs")
                target = attrs.get("href") if isinstance(attrs, dict) else None
                require(nonempty(target) and target.startswith(("https://", "mailto:", "tel:")), "协议包含非预期链接")
                if target != text:
                    text += "（" + target + "）"
        return text

    def visit(node, depth, prefix=""):
        require(depth <= 20, "协议层级过深")
        kind = node.get("type")
        if kind in ("paragraph", "heading"):
            text = "".join(inline(x) for x in children(node))
            if text.strip():
                style = "heading" if kind == "heading" else ("item" if prefix else "paragraph")
                blocks.append({"style": style, "text": prefix + text})
        elif kind in ("orderedList", "bulletList"):
            attrs = node.get("attrs") or {}
            require(isinstance(attrs, dict), "列表格式错误")
            start = attrs.get("start", 1)
            require(positive(start), "列表起点无效")
            for i, item in enumerate(children(node), start):
                require(item.get("type") == "listItem", "列表项格式错误")
                visit(item, depth + 1, f"{i}. " if kind == "orderedList" else "• ")
        elif kind in ("doc", "blockquote", "listItem"):
            for i, part in enumerate(children(node)):
                visit(part, depth + 1, prefix if i == 0 else "")
        elif kind != "horizontalRule":
            raise ValueError("协议含图片或不支持的节点，需先提供完整文字版")

    visit(root, 0)
    require(any(b["style"] != "heading" for b in blocks), "没有可读正文")
    return blocks


def verify_document(doc, published):
    require(isinstance(doc, dict) and isinstance(doc.get("type"), str) and doc["type"] in TYPES, "未知文档类型")
    require(positive(doc.get("version")) and doc.get("title") == TYPES[doc["type"]], "版本或标题不匹配")
    blocks = doc.get("blocks")
    require(isinstance(blocks, list) and blocks and all(
        isinstance(b, dict) and b.get("style") in ("paragraph", "heading", "item") and nonempty(b.get("text"))
        for b in blocks
    ) and any(b["style"] != "heading" for b in blocks), "文档正文不完整")
    if published:
        require(nonempty(doc.get("articleID")) and positive(doc.get("articleVersion")), "缺少已发布文章标识")
        raw = doc.get("sourceBody")
        require(nonempty(raw) and doc.get("textSHA256") == digest(raw), "正文摘要与生效版本不一致")
        require(render(raw) == blocks, "离线正文与已发布版本不符")


def verify(bundle):
    require(isinstance(bundle, dict) and type(bundle.get("format")) is int and bundle["format"] == 1, "协议格式无效")
    status = bundle.get("status")
    require(status in ("review_draft", "published"), "未识别的协议状态")
    docs = bundle.get("documents")
    require(isinstance(docs, list) and len(docs) == len(TYPES), "必须同时提供四份协议和清单")
    for doc in docs:
        verify_document(doc, status == "published")
    require({d["type"] for d in docs} == set(TYPES), "协议或清单重复")
    return status


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ValueError("正式协议接口发生重定向，已停止导入")


def public_read(path):
    from_values = (ROOT / "App/Config/Base.xcconfig").read_text(encoding="utf-8")
    def setting(name):
        match = re.search(rf"^{name}\s*=\s*([\d.]+)\s*$", from_values, re.MULTILINE)
        require(match, f"未找到 {name}")
        return match.group(1)
    request = Request(ORIGIN + path, headers={
        "X-App-Id": "couli", "X-Platform": "ios", "X-Channel": "appstore", "X-Trace-Id": str(uuid.uuid4()),
        "X-App-Version": setting("MARKETING_VERSION"), "X-Build": setting("COULI_BUILD_NUMBER"),
        "Accept": "application/json", "Cache-Control": "no-cache",
    })
    with build_opener(NoRedirect).open(request, timeout=15) as response:
        data = response.read(LIMIT + 1)
    require(len(data) <= LIMIT, "协议响应过大")
    obj = json.loads(data)
    require(isinstance(obj, dict) and obj.get("code") == 0 and isinstance(obj.get("data"), dict), "读取线上协议失败")
    return obj["data"]


def build(fetch=public_read):
    output = {"format": 1, "status": "published", "documents": []}
    for kind, title in TYPES.items():
        meta = fetch("/v1/agreements/" + kind)
        ident = meta["article_id"]
        require(meta["type"] == kind and positive(meta["version"]) and positive(meta["article_version"]), "协议版本不匹配")
        require(isinstance(ident, str) and re.fullmatch(r"[0-9a-zA-Z_-]{1,64}", ident), "文章标识格式不符")
        article = fetch(f"/v1/articles/{ident}?version={meta['article_version']}")
        require(article["article_id"] == ident and article["category"] == "agreement" and
                article["version"] == meta["article_version"], "文章归属或版本不匹配")
        raw = article["body"]
        require(nonempty(raw) and digest(raw) == meta["text_sha256"], "文章正文摘要不一致")
        output["documents"].append({
            "type": kind, "title": title, "version": meta["version"], "blocks": render(raw),
            "articleID": ident, "articleVersion": meta["article_version"],
            "textSHA256": meta["text_sha256"], "sourceBody": raw,
        })
    verify(output)
    return output


def sync(destination=RESOURCE, fetch=public_read):
    data = (json.dumps(build(fetch), ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    require(len(data) <= LIMIT, "离线协议文件超过应用限制")
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            tmp.close()
            os.replace(tmp.name, destination)
        finally:
            Path(tmp.name).unlink(missing_ok=True)


def check(path=RESOURCE):
    data = path.read_bytes()
    require(len(data) <= LIMIT, "离线协议文件超过应用限制")
    return verify(json.loads(data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sync", action="store_true", help="从正式接口同步四份当前生效的协议和清单")
    args = parser.parse_args()
    try:
        if args.sync:
            sync()
        print(check())
    except (OSError, URLError, KeyError, ValueError, TypeError, RecursionError) as error:
        print(f"协议校验失败，未导入新文档。{error}", file=sys.stderr)
        sys.exit(1)
