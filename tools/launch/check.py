#!/usr/bin/env python3
"""提审预检：列出正式包离能提交 App Store 还差什么。

  python3 tools/launch/check.py [--online] [Couli.app]
  --online 还会从生产服务读取当前配置及四份现行协议，不写文件。

只读仓库；给了 Release 包时另核对包里的实际声明。有「拦住」的项退出 1，读不到文件或解析失败退出 2。
它是发布前的门槛，不进 verify.sh：资料没给齐时日常开发不该变红。
"""
from hashlib import sha256
import json
import plistlib
import re
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

import agreements
import production

ROOT = Path(__file__).resolve().parents[2]
OWNER, DEV, LEGAL = "负责人", "开发", "法务"
# 直接影响用户授权或财产的草稿文案：单独列出，要逐句定稿（规划 06 Q-F1、Q-F4、Q-F14）。
LEGAL_TEXT = re.compile(r'"((?:privacy|deletion|labor|realname|clipboard\.consent|perm)\.[\w.]+)"\s*:')
DRAFT_MARK = "不得提审"
# 生产当前和备用公钥指纹（#45 的交接原件，SPKI DER）。换钥需一同更新此表和 N22BridgeOriginsWiringTests。
PRODUCTION_KEYS = {
    "config-prod-2026-12a": "b3ea8331393995fb730ed299b0420298f239223785b425f7bdf772c14a8c240d",
    "config-prod-2026-12b": "965e55158e64f986f3f0feecbc8b3860d7f6ab05c9d8c5a029cf22bc4ee44522",
}


def trusted_keys(spec):
    """只比对已核对的公钥指纹，不在预检日志中输出任何密钥原文。"""
    if not isinstance(spec, str):
        return False
    items = [item for item in re.split(r"[,\s]+", spec.strip()) if item]
    if len(items) != len(PRODUCTION_KEYS):
        return False
    entries = {}
    for item in items:
        fields = item.split(":")
        if len(fields) != 3 or fields[0] != "prod" or fields[1] in entries:
            return False
        if not re.fullmatch("[0-9a-fA-F]{182}", fields[2]):
            return False
        entries[fields[1]] = sha256(bytes.fromhex(fields[2])).hexdigest()
    return entries == PRODUCTION_KEYS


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


def draft_sources():
    """与审阅清单共用一份扫描范围。"""
    for folder in [ROOT / "App/Sources", *sorted(ROOT.glob("Packages/*/Sources"))]:
        for path in sorted(folder.rglob("*.swift")):
            text = path.read_text(encoding="utf-8")
            if DRAFT_MARK in text and "Draft" in path.name + text:
                yield path, text


def source_blockers():
    base = read("App/Config/Base.xcconfig")
    hosts = release_branch(read("App/Sources/Environment/AppEnvironment+Endpoints.swift"))
    code = [line for line in hosts.splitlines() if not line.lstrip().startswith("//")]
    if any(".invalid" in line for line in code):
        yield OWNER, "正式接口域名还是占位地址，正式包连不上服务"
    if not setting(base, "DEVELOPMENT_TEAM"):
        yield OWNER, "没有 Apple 开发者 Team ID，不能签名和上传"
    if not trusted_keys(setting(base, "COULI_CONFIG_SIGN_KEYS_PROD")):
        yield OWNER, "生产配置验签公钥缺失或与已核对的两把公钥不一致"
    if not re.fullmatch(r"[1-9][0-9]+", setting(base, "COULI_APP_STORE_ID")):
        yield DEV, "缺少 App Store 数字 ID，无法打开更新目标"
    try:
        production.read(production.RESOURCE)
    except (ValueError, OSError, TypeError, RecursionError):
        yield DEV, "缺少当前构建的生产搜索配置或配置无效，请从正式服务导出后重新打包"
    if agreements.check() != "published":
        yield LEGAL, "包内隐私政策、用户协议和两份清单是内部审阅稿，需导入正式生效版本"
    gate = read("Packages/Core/Sources/MeCore/DeleteAccountEntry.swift")
    if re.search(r"sinceIOS: String\? = nil", gate):
        yield DEV, "注销账号入口关着，App Store 要求能注册的 App 必须能在 App 内注销"
    drafts = list(draft_sources())
    legal = {key for _path, text in drafts for key in LEGAL_TEXT.findall(text)}
    if legal:
        yield LEGAL, f"隐私、注销、实名、劳务相关的草稿文案还有 {len(legal)} 条没定稿"
    if drafts:
        yield OWNER, f"界面文案还有 {len(drafts)} 个文件标着「{DRAFT_MARK}」"


def privacy_blockers(app):
    """Compare the compiled plist with the reviewed source, allowing XML or binary encoding."""
    name = "PrivacyInfo.xcprivacy"
    try:
        with (app / name).open("rb") as file:
            installed = plistlib.load(file)
        with (ROOT / "App/Resources" / name).open("rb") as file:
            source = plistlib.load(file)
        if not isinstance(installed, dict) or not installed.get("NSPrivacyCollectedDataTypes"):
            yield DEV, "安装包隐私清单没有列出收集的数据"
        elif plistlib.dumps(installed) != plistlib.dumps(source):
            yield DEV, "安装包隐私清单与源码中的数据种类、用途、追踪或系统 API 声明不一致"
    except (OSError, ValueError, TypeError, OverflowError, plistlib.InvalidFileException, ExpatError):
        yield DEV, "隐私清单缺失或无法读取，请核对源码和已签名的安装包"


LOTTIE_PRIVACY = {
    "NSPrivacyTracking": False,
    "NSPrivacyTrackingDomains": [],
    "NSPrivacyCollectedDataTypes": [],
    "NSPrivacyAccessedAPITypes": [{
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
        "NSPrivacyAccessedAPITypeReasons": ["C617.1"],
    }],
}


def framework_blockers(app):
    """Check the shipped SDK and declarations separately from the app's own disclosure."""
    framework = app / "Frameworks/Lottie.framework"
    license_name = "Lottie-LICENSE.txt"
    try:
        permitted = {app / "PrivacyInfo.xcprivacy", framework / "PrivacyInfo.xcprivacy"}
        if set(app.rglob("*.xcprivacy")) - permitted:
            yield DEV, "安装包发现未经核对的隐私清单，请对照第三方清单"
        if set(app.rglob("*.framework")) - {framework}:
            yield DEV, "安装包发现未经核对的框架，请核对 SDK 用途和隐私清单"
        info = plistlib.loads((framework / "Info.plist").read_bytes())
        if (not isinstance(info, dict) or info.get("CFBundleIdentifier") != "com.airbnb.Lottie"
                or info.get("CFBundleShortVersionString") != "4.6.1"
                or not (framework / "Lottie").stat().st_size):
            yield DEV, "Lottie 版本、标识或二进制与审核记录不符"
        sdk = plistlib.loads((framework / "PrivacyInfo.xcprivacy").read_bytes())
        if plistlib.dumps(sdk) != plistlib.dumps(LOTTIE_PRIVACY):
            yield DEV, "Lottie 的采集、跟踪或系统 API 声明与审核记录不符"
        notice = ROOT / "App/Resources/Notices" / license_name
        if (app / license_name).read_bytes() != notice.read_bytes():
            yield DEV, "安装包内的 Lottie 许可证与源码不一致"
    except (OSError, ValueError, TypeError, OverflowError, plistlib.InvalidFileException, ExpatError):
        yield DEV, "无法核对 Lottie 框架、隐私清单或许可证，请检查完整安装包"


def bundle_blockers(app):
    with open(app / "Info.plist", "rb") as file:
        info = plistlib.load(file)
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
    if not trusted_keys(info.get("CouliConfigSignKeys")):
        yield DEV, "安装包未正确包含生产环境的当前和备用验签公钥"
    snapshot = app / production.RESOURCE.name
    if production.RESOURCE.is_file() and (
            not snapshot.is_file() or snapshot.read_bytes() != production.RESOURCE.read_bytes()):
        yield DEV, "安装包内的搜索配置缺失或与当前生产快照不一致"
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
    if any(key.endswith("UsageDescription") and key != "NSPhotoLibraryAddUsageDescription" for key in info):
        yield DEV, "安装包新增了未经核对的系统权限用途说明"
    yield from privacy_blockers(app)
    yield from framework_blockers(app)
    if not info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon"):
        yield DEV, "没有 App 图标"


def main(args):
    online = "--online" in args
    args = [arg for arg in args if arg != "--online"]
    if len(args) > 1 or any(arg.startswith("-") for arg in args):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        found = list(source_blockers())
        if args:
            found += bundle_blockers(Path(args[0]))
        if online:
            try:
                production.verify()
            except (OSError, KeyError, ValueError, TypeError, RecursionError) as error:
                found.append((DEV, f"线上配置和已发布协议尚未通过核对。{error}"))
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException) as error:
        print(f"预检出错：{error}", file=sys.stderr)
        return 2
    for owner, text in found:
        print(f"拦住  [{owner}] {text}")
    print(f"共 {len(found)} 项拦住提审" if found else "没有拦住提审的项")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
