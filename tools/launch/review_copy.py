#!/usr/bin/env python3
"""Export review copies with source locations. Never modifies Swift or approves a draft."""
import argparse
import hashlib
from html import escape
import json
from pathlib import Path
import re
import sys

import check
import review_policy

EXTRA = ("App/Sources/Agent/AgentDraftTexts.swift", "Packages/Core/Sources/HomeCore/HomeTextDrafts.swift")
DICT = "contracts/snapshot/contracts/texts.default.json"
KEY = re.compile(r'"([\w.-]+)"\s*:\s*("""\n[\s\S]*?\n[ \t]*"""|"(?!")(?:[^"\\\n]|\\.)*"|""(?!"))')
STRING = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
NAME = re.compile(r'\b(?:let|func)\s+([\w]+)')
HAN = re.compile(r'[\u3400-\u9fff]')
SENSITIVE = ("privacy.", "deletion.", "labor.", "realname.", "clipboard.consent.", "perm.")
ACCOUNT = ("appeal.", "data_copy.", "reverify.", "risk_notice.data_copy_entry")
CATEGORIES = {
    "privacy": "隐私与授权", "deletion": "注销账号", "realname": "实名认证", "labor": "劳务协议",
    "perm": "权限说明", "clipboard": "剪贴板",
    "reverify": "身份核实", "data_copy": "个人信息副本", "appeal": "申诉", "risk_notice": "账号状态",
}


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def decode(literal):
    # Keep Swift interpolation visible for the reviewer.
    if literal.startswith('"""'):
        _, *body, end = literal.split("\n")
        indent = end[:-3]
        if any(line and not line.startswith(indent) for line in body):
            raise ValueError("多行 Swift 文案缩进不一致，需人工检查")
        return "\n".join(decode('"' + line[len(indent):] + '"') for line in body)
    return json.loads(literal.replace('\\(', '\\\\('))


def row(section, key, value, source, line):
    location = f"{source}#{line}"
    fingerprint = digest(json.dumps([source, key, value], ensure_ascii=False))
    return {"section": section, "key": key, "value": value, "source": location, "id": fingerprint}


def extract(path, text):
    relative = str(path.relative_to(check.ROOT))
    code = "\n".join("" if line.lstrip().startswith("//") else line for line in text.splitlines())
    seen = set()
    for match in KEY.finditer(code):
        key, value = match.groups()
        line = code.count("\n", 0, match.start()) + 1
        seen.add(line)
        seen.add(code.count("\n", 0, match.end()) + 1)
        section = "界面草稿"
        if key.startswith(SENSITIVE):
            section = "优先核对"
        elif key.startswith(ACCOUNT):
            section = "账号与副本"
        elif path.name == "AgentDraftTexts.swift":
            section = "AI 助手"
        elif path.name == "HomeTextDrafts.swift":
            section = "首页补充"
        yield row(section, key, decode(value), relative, line)
    if path.name not in ("ShellDraftTexts.swift", "UpdateDraftTexts.swift"):
        return
    name = ""
    for line, code_line in enumerate(code.splitlines(), start=1):
        if line in seen:
            continue
        if found := NAME.search(code_line):
            name = found[1]
        for match in STRING.finditer(code_line):
            if not HAN.search(match[1]):
                continue
            section = "首启与基本模式" if path.name.startswith("Shell") else "界面草稿"
            yield row(section, path.stem + "." + name, decode(match[0]), relative, line)


def inventory():
    drafts = list(check.draft_sources())
    required = {key for _, text in drafts for key in check.LEGAL_TEXT.findall(text)}
    rows, files = [], []
    for path, text in drafts:
        found = list(extract(path, text))
        files.append({"path": str(path.relative_to(check.ROOT)), "count": len(found), "sha256": digest(text)})
        rows.extend(found)
    extracted = {item["key"] for item in rows if item["section"] == "优先核对"}
    if extracted != required:
        raise ValueError(f"需要手动复核这些动态值 {sorted(required ^ extracted)}")
    for source in EXTRA:
        path = check.ROOT / source
        if path.is_file() and path not in {item[0] for item in drafts}:
            rows.extend(extract(path, check.read(source)))
    raw = check.read(DICT)
    for index, line in enumerate(raw.splitlines(), 1):
        for match in KEY.finditer(line):
            if match[1].startswith(SENSITIVE + ACCOUNT):
                rows.append(row("契约对照", match[1], decode(match[2]), DICT, index))
    priority = ["优先核对", "首启与基本模式", "AI 助手", "账号与副本", "契约对照", "界面草稿", "首页补充"]
    rows.sort(key=lambda item: (priority.index(item["section"]), item["key"], item["source"]))
    seen = set()
    for item in rows:
        if item["id"] in seen:
            item["id"] = digest(item["id"] + item["source"])
        seen.add(item["id"])
    if len(seen) != len(rows):
        raise ValueError("存在无法区分的重复文案")
    version = digest(json.dumps([files, rows], ensure_ascii=False, sort_keys=True))
    return {"version": version, "files": files, "priorityCount": len(required), "rows": rows}


def compatible_notes(data, previous):
    """Only carry over annotations for unchanged rows in a verified earlier inventory."""
    if previous is None:
        return {}
    old = json.loads(previous.read_text(encoding="utf-8"))
    if not isinstance(old, dict) or not all(isinstance(old.get(key), list) for key in ("files", "rows")):
        raise ValueError("旧文案清单结构有误")
    version = digest(json.dumps([old["files"], old["rows"]], ensure_ascii=False, sort_keys=True))
    if version != old.get("version"):
        raise ValueError("旧文案清单内容与版本不符")
    if version == data["version"]:
        return {}
    current = {r["id"]: r for r in data["rows"]}
    common, seen = [], set()
    for row in old["rows"]:
        if not isinstance(row, dict) or any(not isinstance(row.get(k), str) for k in ("id", "key", "value", "source")):
            raise ValueError("旧文案清单有不完整的记录")
        key = row["id"]
        if key in seen:
            raise ValueError("旧文案清单有重复记录")
        seen.add(key)
        now = current.get(key)
        if now and row["key"] == now["key"] and row["value"] == now["value"] and (
            row["source"].rsplit("#", 1)[0] == now["source"].rsplit("#", 1)[0]
        ):
            common.append(key)
    return {"version": version, "ids": common}


def make_html(data, include_policy=False, previous=None):
    template = Path(__file__).with_name("review_copy.html").read_text(encoding="utf-8")
    lines = []
    for item in data["rows"]:
        kind = escape(item["section"])
        path, number = item["source"].rsplit("#", 1)
        group = CATEGORIES.get(item["key"].split(".")[0], Path(path).stem)
        lines.append(
            f'<article data-id="{item["id"]}" data-group="{kind}"><div><b>{escape(group)}</b> · {kind}'
            f'<code>{escape(item["key"])}</code></div><p>{escape(item["value"])}</p>'
            f'<details><summary>来源与审阅意见</summary><small>{escape(path)} · 第 {number} 行</small>'
            f'<label>意见<textarea rows="2" aria-label="{escape(item["key"])} 审阅意见"></textarea></label>'
            f'</details></article>'
        )
    files = "".join(f'<li>{escape(item["path"])} · {item["count"]} 项</li>' for item in data["files"])
    groups = list(dict.fromkeys(item["section"] for item in data["rows"]))
    buttons = "".join(f'<option>{escape(group)}</option>' for group in groups)
    policy = '<a href="agreements.html">打开协议第二稿与界面文案对照 ↗</a>' if include_policy else ""
    inputs = previous if isinstance(previous, (list, tuple)) else [previous]
    older = {}
    for path in inputs:
        match = compatible_notes(data, path)
        if match:
            older[match["version"]] = match["ids"]
    hint = ""
    if older:
        counts = "、".join(f'{key[:8]}（{len(ids)} 条）' for key, ids in older.items())
        hint = (f'<p>可导入这些旧版中原文未改动的批注。{counts}。'
                '如有文案改变、意见冲突或未找到原文，整份文件都不会导入。导入后请再导出本版批注。</p>')
    return (template.replace("@@POLICY@@", policy)
            .replace("@@OLDER@@", json.dumps(older)).replace("@@IMPORT_HINT@@", hint)
            .replace("@@VERSION@@", data["version"]).replace("@@FILES@@", files)
            .replace("@@FILECOUNT@@", str(len(data["files"]))).replace("@@PRIORITY@@", str(data["priorityCount"]))
            .replace("@@GROUPS@@", buttons).replace("@@CONTENTS@@", "\n".join(lines)))


def export(destination, previous=None):
    data = inventory()
    destination.mkdir(parents=True, exist_ok=True)
    html = make_html(data, review_policy.write(destination, data), previous)
    (destination / "copy.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (destination / "index.html").write_text(html, encoding="utf-8")
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--previous", type=Path, action="append",
                        help="旧版审阅包的 copy.json，可多次指定。仅接收原文未改变的批注")
    try:
        args = parser.parse_args()
        index = export(args.destination, args.previous)
        print(len(index["files"]), "个标记文件，", index["priorityCount"], "个优先核对键，",
              len(index["rows"]), "条文本和对照记录")
    except (ValueError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
