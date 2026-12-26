#!/usr/bin/env python3
"""提审预检：列出正式包离能提交 App Store 还差什么。

  python3 tools/launch/check.py [Couli.app]

只读仓库；给了 Release 包时另核对包里的实际声明。有「拦住」的项退出 1，读不到文件或解析失败退出 2。
它是发布前的门槛，不进 verify.sh：资料没给齐时日常开发不该变红。
"""
import json
import plistlib
import re
import sys
from pathlib import Path

import agreements

ROOT = Path(__file__).resolve().parents[2]
OWNER, DEV, LEGAL = "负责人", "开发", "法务"
# 直接影响用户授权或财产的草稿文案：单独列出，要逐句定稿（规划 06 Q-F1、Q-F4、Q-F14）。
LEGAL_TEXT = re.compile(r'"((?:privacy|deletion|labor|realname|clipboard\.consent|perm)\.[\w.]+)"\s*:')
DRAFT_MARK = "不得提审"


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def setting(text, name):
    """xcconfig 里的一项取值（没写返回空串）。"""
    found = re.search(rf"^{name}[ \t]*=[ \t]*(.*)$", text, re.M)
    return found.group(1).strip() if found else ""


def release_branch(swift):
    """去掉 #if DEBUG 到 #else / #endif 之间的内容。"""
    out, skipping = [], False
    for line in swift.splitlines():
        text = line.strip()
        if text == "#if DEBUG":
            skipping = True
        elif text in ("#else", "#endif"):
            skipping = False
        elif not skipping:
            out.append(line)
    return "\n".join(out)


def source_blockers():
    base = read("App/Config/Base.xcconfig")
    hosts = release_branch(read("App/Sources/Environment/AppEnvironment+Endpoints.swift"))
    code = [line for line in hosts.splitlines() if not line.lstrip().startswith("//")]
    if any(".invalid" in line for line in code):
        yield OWNER, "正式接口域名还是占位地址，正式包连不上服务"
    if not setting(base, "DEVELOPMENT_TEAM"):
        yield OWNER, "没有 Apple 开发者 Team ID，不能签名和上传"
    if not setting(base, "COULI_CONFIG_SIGN_KEYS_PROD"):
        yield OWNER, "缺少生产环境配置验签公钥，帮助和在线协议等可信网页不可用"
    if not re.fullmatch(r"[1-9][0-9]+", setting(base, "COULI_APP_STORE_ID")):
        yield DEV, "缺少 App Store 数字 ID，无法打开更新目标"
    if agreements.check() != "published":
        yield LEGAL, "包内隐私政策、用户协议和两份清单是内部审阅稿，需导入正式生效版本"
    gate = read("Packages/Core/Sources/MeCore/DeleteAccountEntry.swift")
    if re.search(r"sinceIOS: String\? = nil", gate):
        yield DEV, "注销账号入口关着，App Store 要求能注册的 App 必须能在 App 内注销"
    drafts, legal = [], set()
    for folder in ["App/Sources", *(str(p.relative_to(ROOT)) for p in ROOT.glob("Packages/*/Sources"))]:
        for path in sorted((ROOT / folder).rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            if DRAFT_MARK in text and "Draft" in path.name + text:
                drafts.append(path.name)
                legal.update(LEGAL_TEXT.findall(text))
    if legal:
        yield LEGAL, f"隐私、注销、实名、劳务相关的草稿文案还有 {len(legal)} 条没定稿"
    if drafts:
        yield OWNER, f"界面文案还有 {len(drafts)} 个文件标着「{DRAFT_MARK}」"


def bundle_blockers(app):
    with open(app / "Info.plist", "rb") as file:
        info = plistlib.load(file)
    with open(app / "PrivacyInfo.xcprivacy", "rb") as file:
        privacy = plistlib.load(file)
    with open(ROOT / "contracts/snapshot/contracts/apps.json", encoding="utf-8") as file:
        inbound = json.load(file)["inbound"]
    base = read("App/Config/Base.xcconfig")
    for field, expected in [
        ("CFBundleIdentifier", "com.couli.app"),
        ("CFBundleShortVersionString", setting(base, "MARKETING_VERSION")),
        ("CFBundleVersion", setting(base, "COULI_BUILD_NUMBER")),
        ("CouliAppStoreID", setting(base, "COULI_APP_STORE_ID")),
    ]:
        if info.get(field) != expected:
            yield DEV, f"{field} 与正式版本配置不一致"
    installed = app / agreements.RESOURCE.name
    if not installed.is_file() or installed.read_bytes() != agreements.RESOURCE.read_bytes():
        yield DEV, "安装包内协议缺失或与当前审核版本不一致"
    if info.get("CouliBuildConfiguration") != "Release":
        yield DEV, "这不是 Release 包"
    want = [i["scheme"] for i in inbound if i["kind"] == "custom_scheme" and "ios" in i["platforms"]]
    have = [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
    if have != want:
        yield DEV, f"自有链接声明不对：包里 {have}，契约 {want}"
    if not info.get("NSPhotoLibraryAddUsageDescription"):
        yield DEV, "没有相册用途说明"
    if info.get("ITSAppUsesNonExemptEncryption") is not False:
        yield DEV, "没有声明加密出口合规"
    if not privacy.get("NSPrivacyCollectedDataTypes"):
        yield DEV, "隐私清单没有列出收集的数据"
    if not info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon"):
        yield DEV, "没有 App 图标"


def main(args):
    if len(args) > 1:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        found = list(source_blockers())
        if args:
            found += bundle_blockers(Path(args[0]))
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException) as error:
        print(f"预检出错：{error}", file=sys.stderr)
        return 2
    for owner, text in found:
        print(f"拦住  [{owner}] {text}")
    print(f"共 {len(found)} 项拦住提审" if found else "没有拦住提审的项")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
