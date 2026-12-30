"""Make the four exact internal offline texts easy to compare to the app, without any network access."""
from collections import defaultdict
from html import escape
import json
from pathlib import Path
import re

import check

SCENES = (
    ("首次打开与基本模式", "重点核对默认开关、剪贴板在本机识别的条件、拒绝后的可用功能。", (
        ("隐私政策第 2 至 5 节", "privacy-2"), ("收集清单", "collect_list"),
    ), ("ShellDraftTexts.launchIntro", "ShellDraftTexts.launchPoints", "ShellDraftTexts.secondBody")),
    ("实名认证", "第二稿仅称“实名核验服务商”。界面依据项目的 BR-ID-25 填入阿里云，需核实服务方、未通过时的处理和留存安排。", (
        ("隐私政策第 3 节", "privacy-3"), ("保存期限", "privacy-8"), ("权利与注销", "privacy-10"),
    ), ("realname.consent.item1", "realname.consent.item2", "realname.consent.item3",
        "realname.consent.body", "realname.consent.check")),
    ("AI 授权与撤回", "这是单独授权说明。第二稿允许拒绝，撤回后可申请查阅或删除历史。发布版仍不使用送审稿取得授权。", (
        ("隐私政策第 5 节", "privacy-5"), ("第三方清单", "sdk_list"), ("保存期限", "privacy-8"),
    ), ("notice", "check", "agent.draft.withdraw.confirm_body")),
    ("余额与注销", "请核对人工处理、放弃条件、撤回期限和保留记录。天数取自当前 App 配置，和第二稿逐项比对。", (
        ("用户协议第 9 条", "agreement-9"), ("隐私政策第 10 节", "privacy-10"), ("联系邮箱", "privacy-12"),
    ), ("deletion.funds.settle_first", "deletion.funds.review_negative", "deletion.funds.contact",
        *(f"deletion.notice.{i}" for i in range(1, 7)), "deletion.waiver")),
    ("首次提现与劳务协议", "送审包只有用户协议和隐私政策。这里只列出签署提示。劳务协议全文、适用版本和签署凭证仍须单独核实。", (
        ("用户协议第 5 条", "agreement-5"),
    ), ("labor.intro", "labor.check", "labor.unavailable")),
    ("旧号身份核实", "与首次实名分开核对。请确认号码比对、失败次数限制及人工处理说明。第三方重新授权文案仅供核对，当前未开放相应渠道。", (
        ("信息收集", "privacy-3"), ("信息保护", "privacy-9"), ("权利与注销", "privacy-10"),
    ), ("reverify.desc", "reverify.id.note", "reverify.id.fail_limit", "reverify.manual.desc", "reverify.oauth.desc")),
    ("下载个人信息副本", "核对副本生成时间、有效期和短信提取码。第二稿写明临时下载文件 24 小时后失效。界面按服务端返回的到期时间展示，正式服务仍需验证。", (
        ("保存期限", "privacy-8"), ("权利与注销", "privacy-10"),
    ), ("risk_notice.data_copy_entry", "data_copy.detail", "data_copy.generated", "data_copy.expires",
        "data_copy.unavailable", "data_copy.failed")),
    ("账号与订单申诉", "请核对申诉会收集哪些信息、如何查看进度、处理期间有哪些限制，以及材料的保存期限。", (
        ("信息收集", "privacy-3"), ("保存期限", "privacy-8"), ("咨询与投诉", "privacy-12"),
    ), ("appeal.content_label", "appeal.note.banned", "appeal.note.frozen", "appeal.form.desc.order")),
)


def days():
    source = check.read("Packages/Core/Sources/MeCore/AccountDraftTexts.swift")
    result = {}
    for name, token in [("coolingDays", "cooling_days"), ("processWorkdays", "process_workdays")]:
        match = re.search(r"public static let " + name + r" = ([1-9]\d*)\s*$", source, flags=re.M)
        if not match:
            raise ValueError(f"未找到注销天数 {name}")
        result["{" + token + "}"] = match[1]
    return result


def scenes(inventory):
    inputs = defaultdict(list)
    for item in inventory["rows"]:
        if item["section"] in ("首启与基本模式", "优先核对", "AI 助手", "账号与副本"):
            inputs[item["key"]].append(item)
        elif item["section"] == "契约对照" and item["key"].startswith(
            ("reverify.", "risk_notice.data_copy_entry", "appeal.form.desc.order")
        ):
            inputs[item["key"]].append(item)
    variables = days()
    for index, (title, note, refs, keys) in enumerate(SCENES, 1):
        yield f'<section class="scene"><p class="num">0{index}</p><h3>{title}</h3><p>{note}</p>'
        yield '<p class="refs">' + ''.join(f'<a href="#{ref}">{text}</a>' for text, ref in refs) + '</p>'
        yield '<details><summary>展开界面文案并批注</summary>'
        for key in keys:
            rows = inputs[key]
            if not rows or len(rows) > 1 and not key.endswith(".launchPoints"):
                raise ValueError(f"文案缺失或重复 {key}")
            for row in sorted(rows, key=lambda item: int(item["source"].rsplit("#", 1)[1])):
                value = row["value"]
                for var, number in variables.items():
                    value = value.replace(var, number)
                origin = "<small>共用文案字典</small>" if row["section"] == "契约对照" else ""
                yield (f'<div class="piece">{origin}<p>{escape(value)}</p>'
                       f'<a target="couliNotes" href="index.html#note-{row["id"]}">批注此项 ↗</a></div>')
        yield '</details></section>'


def body(document):
    group = document["type"]
    chapters = [item for item in document["blocks"] if item.get("role") == "chapter"]
    links = ''.join(f'<a href="#{group}-{i}">{escape(item["text"])}</a>' for i, item in enumerate(chapters, 1))
    yield f'<article class="document" id="{group}"><h2>{escape(document["title"])}</h2>'
    yield f'<nav aria-label="章节目录" class="chapters">{links}</nav>'
    index = 0
    for item in document["blocks"]:
        text, role = escape(item["text"]), item.get("role")
        if role == "chapter":
            index += 1
            yield f'<h3 class="chapter" id="{group}-{index}">{text}</h3>'
        elif role == "topic":
            yield f'<h4>{text}</h4>'
        elif role == "field":
            label, _, value = text.partition("\n")
            yield f'<dl><dt>{label}</dt><dd>{value}</dd></dl>'
        elif role in ("title", "metadata"):
            yield f'<p class="meta">{text}</p>'
        else:
            yield f'<p>{text}</p>'
    yield '<a class="up" href="#start">返回审阅重点 ↑</a></article>'


def render(bundle, inventory):
    if bundle.get("status") != "review_draft" or bundle.get("draftEdition") != 2:
        raise ValueError("仅适用 2026 年 12 月 25 日指定的第二稿")
    documents = bundle["documents"]
    if [d["type"] for d in documents] != ["privacy", "agreement", "collect_list", "sdk_list"]:
        raise ValueError("送审文档种类、顺序不一致")
    template = Path(__file__).with_name("review_policy.html").read_text(encoding="utf-8")
    links = ''.join(f'<a href="#{d["type"]}">{escape(d["title"])}</a>' for d in documents)
    return (template.replace("@@LINKS@@", links)
            .replace("@@SCENES@@", "\n".join(scenes(inventory)))
            .replace("@@DOCS@@", "\n".join(line for d in documents for line in body(d))))


def write(destination, inventory):
    bundle = json.loads(check.read("App/Resources/BundledAgreements.json"))
    if bundle.get("status") != "review_draft":
        return False
    html = render(bundle, inventory)
    (destination / "agreements.html").write_text(html, encoding="utf-8")
    return True
