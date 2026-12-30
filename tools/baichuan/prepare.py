#!/usr/bin/env python3
"""Build a disposable, device-only Staging project for APP-23. No credentials in the source tree."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = "iOS 版AlibcTradeUltimateSDK_all_package_50018.zip"
ARCHIVE_DIGEST = "e5291469e34c8c1caf3949f2972320a63c7e03fcf5ce3d1bceca374ac0872a3e"
V6_FILE = "yw_1222_baichuan.jpg"
FMDB_COMMIT = "1227a3fa2b9916bfd75fe380eb45cd210e69e251"  # ccgus/fmdb 2.7.12
QUERIES = {"tbopen", "tmall", "taobaolite"}
BUNDLES = {"AlibabaAuthSDK.bundle", "SmartLink.bundle", "NBBizResource.bundle"}
FRAMEWORKS = frozenset("""
    AlibabaAuthEntrance AlibabaAuthExt AlibabaAuthSDK AlibcLinkPartnerSDK AlibcTradeBaseContainer
    AlibcTradeCommonSDK AlibcTradeContainer AlibcTradeUltimateBizSDK AlibcTradeUltimateSDK
    MunionBcAdSDK
    MtopSDK SGIndieKit SGMain SGMiddleTier SGNoCaptcha SGSecurityBody SecurityGuardSDK
    UT UTDID UT_AppMonitor UT_Common UT_Core mtopcoreopen mtopext
""".split())
SYSTEM = """
    CoreGraphics CoreText CoreFoundation SystemConfiguration CoreTelephony Security CoreLocation
    CoreMotion JavaScriptCore WebKit Network ImageIO AVFoundation MediaPlayer AudioToolbox SafariServices
    QuartzCore Accelerate Photos CFNetwork CoreServices MobileCoreServices StoreKit Contacts
    LocalAuthentication VideoToolbox CoreMedia CoreVideo UserNotifications MapKit AssetsLibrary
""".split()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as src:
        for block in iter(lambda: src.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def verify_vendor(folder):
    """Check the local V6 manifest. Never print or copy the archived image, keys or manifest."""
    archive = folder / ARCHIVE
    require(checksum(archive) == ARCHIVE_DIGEST, "SDK 压缩包与核验过的 5.0.0.18 不符")
    lines = (folder / "MANIFEST.sha256").read_text(encoding="utf-8").splitlines()
    entries = [line.split(maxsplit=2) for line in lines if not line.startswith("#")]
    entries = [fields for fields in entries if len(fields) == 3 and fields[1] == V6_FILE]
    require(len(entries) == 1 and checksum(folder / V6_FILE) == entries[0][0], "当前 V6 安全图片未通过校验")
    match = re.search(r"\bAppKey\s+([0-9]+)", entries[0][2])
    require(match and "V6" in entries[0][2], "缺少 iOS V6 图片登记信息")
    return "tbopen" + match[1]


def locked_apps(root):
    name = "contracts/apps.json"
    lock = json.loads((root / "contract.lock").read_text(encoding="utf-8"))
    data = (root / "contracts/snapshot" / name).read_bytes()
    require(hashlib.sha256(data).hexdigest() == lock["files"][name], "apps.json 与锁定契约的校验值不一致")
    return json.loads(data)


def registered(apps, expected):
    """The callback key belongs to the client app. It is NOT the union key in an auth response."""
    inbound = [item.get("scheme") for item in apps["inbound"]
               if item.get("kind") == "custom_scheme" and "ios" in item.get("platforms", [])
               and item.get("source_sdk") == "baichuan"]
    queries = [item["ios_scheme"] for item in apps["sdk_queries"]
               if item.get("source_sdk") == "baichuan" and item.get("ios_scheme")]
    return inbound == [expected] and sorted(queries) == sorted(QUERIES)


def unpack(archive, output):
    """Select SDK binaries for native authorization only. Never follow links out of the archive."""
    frameworks = output / "Frameworks"
    resources = output / "Resources"
    resources.mkdir(parents=True)
    with zipfile.ZipFile(archive) as sdk:
        for entry in sdk.infolist():
            path = PurePosixPath(entry.filename)
            require(not path.is_absolute() and ".." not in path.parts, "SDK 包含无效路径")
            if entry.is_dir() or stat.S_ISLNK(entry.external_attr >> 16):
                continue
            parts = path.parts
            if len(parts) < 5 or parts[1] != "Source" or any(s.startswith(".") for s in parts):
                continue
            if parts[2] == "framework" and parts[4] in {name + ".framework" for name in FRAMEWORKS}:
                # The package repeats Munion; use the copy bundled with AlibcTradeUltimateSDK.
                if parts[4] == "MunionBcAdSDK.framework" and parts[3] != "AlibcTradeUltimateSDK":
                    continue
                target = frameworks.joinpath(*parts[4:])
            elif parts[2] == "bundle" and parts[3] in BUNDLES:
                target = resources.joinpath(*parts[3:])
            else:
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with sdk.open(entry) as source, target.open("xb") as dest:
                shutil.copyfileobj(source, dest)
    # UT is a versioned framework. Reinstall only the four known, local relative links.
    ut = frameworks / "UT.framework"
    for name, link in (("Versions/Current", "6.0.0"), ("Headers", "Versions/Current/Headers"),
                       ("Resources", "Versions/Current/Resources"), ("UT", "Versions/Current/UT")):
        (ut / name).symlink_to(link)
    for name in FRAMEWORKS:
        binary = frameworks / (name + ".framework") / name
        require(binary.is_file() and binary.stat().st_size, "缺少 SDK 模块 " + name)
    for name in BUNDLES:
        require((resources / name).is_dir(), "缺少 SDK 资源 " + name)
    version = frameworks / "AlibcTradeUltimateSDK.framework/Info.plist"
    require(plistlib.loads(version.read_bytes())["CFBundleShortVersionString"] == "5.0.0.18", "SDK 版本不一致")
    (resources / "mtopsdk_configuration.plist").write_bytes(plistlib.dumps({"DefaultID": "OPEN"}))


def copy_database(repo, output):
    """Copy only the pinned source, license and upstream privacy manifest, never local working changes."""
    def git(*args):
        return subprocess.check_output(["git", "-C", str(repo), *args])
    names = git("ls-tree", "-r", "--name-only", FMDB_COMMIT, "--", "src/fmdb", "Package.swift",
                "privacy/PrivacyInfo.xcprivacy", "LICENSE.txt").decode().splitlines()
    for name in names:
        target = output / "FMDB" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(git("show", FMDB_COMMIT + ":" + name))
    privacy = output / "FMDB/privacy/PrivacyInfo.xcprivacy"
    require("NSPrivacyTracking" in plistlib.loads(privacy.read_bytes()), "FMDB 原始隐私清单缺失")
    # Upstream points outside its SwiftPM target directory. Xcode may omit that resource.
    bundle = output / "Resources/FMDbPrivacy.bundle"
    bundle.mkdir()
    shutil.copyfile(privacy, bundle / "PrivacyInfo.xcprivacy")
    shutil.copyfile(output / "FMDB/LICENSE.txt", bundle / "LICENSE.txt")


def configure_spec(spec, enabled):
    """This additional project cannot build a Release configuration with the vendor code."""
    spec["packages"]["FMDB"] = {"path": "LocalSDK/FMDB"}
    app = spec["targets"]["Couli"]
    app["dependencies"].append({"package": "FMDB"})
    app["sources"].extend([{"path": "tools/baichuan/native"}, {"path": "LocalSDK/Resources"}])
    settings = app["settings"]["configs"]["Staging"]
    settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] += " COULI_BAICHUAN"
    settings["GCC_PREPROCESSOR_DEFINITIONS"] = "$(inherited) COULI_BAICHUAN_STAGE=1"
    settings["SWIFT_OBJC_BRIDGING_HEADER"] = "tools/baichuan/native/CouliBaichuan.h"
    settings["FRAMEWORK_SEARCH_PATHS"] = '$(inherited) "$(SRCROOT)/LocalSDK/Frameworks"'
    settings["CLANG_ALLOW_NON_MODULAR_INCLUDES_IN_FRAMEWORK_MODULES"] = True
    flags = ["$(inherited)", "-ObjC", "-Wl,-dead_strip_dylibs", "-lc++", "-lz", "-lresolv", "-lsqlite3", "-liconv", "-lbz2"]
    for name in sorted(FRAMEWORKS) + SYSTEM:
        flags.extend(["-framework", name])
    settings["OTHER_LDFLAGS"] = " ".join(flags)
    settings["SUPPORTED_PLATFORMS"] = "iphoneos"
    if not enabled:
        settings["CODE_SIGNING_ALLOWED"] = False
    return spec


def register_return(source, scheme, apps):
    require(re.fullmatch(r"tbopen[0-9]+", scheme), "回调格式无效")
    require(registered(apps, scheme), "缺少百川查询与回调登记")
    queries = sorted(item["ios_scheme"] for item in apps["sdk_queries"]
                     if item.get("source_sdk") == "baichuan" and item.get("ios_scheme"))
    marker = "\t</array>\n#else"
    require(source.count(marker) == 1 and "LSApplicationQueriesSchemes" not in source, "Info.plist 结构有变化")
    extra = (
        "\t\t<dict>\n\t\t\t<key>CFBundleURLName</key>\n\t\t\t<string>com.couli.app.baichuan</string>\n"
        "\t\t\t<key>CFBundleURLSchemes</key>\n\t\t\t<array><string>" + scheme + "</string></array>\n"
        "\t\t</dict>\n\t</array>\n\t<key>LSApplicationQueriesSchemes</key>\n\t<array>\n"
        + "".join("\t\t<string>" + name + "</string>\n" for name in queries)
    )
    return source.replace(marker, extra + marker)


def copy_sources(output):
    # Only paths explicitly tracked by the host project. Never copy local SDKs, profiles or keychains.
    paths = subprocess.check_output([
        "git", "-C", str(ROOT), "ls-files", "-z", "--", "App", "AppTests", "UITests", "Packages",
        "Resources", "tools/ci", "tools/baichuan/native", "project.yml", "contracts", "specs", "contract.lock",
    ]).decode().strip("\0").split("\0")
    for name in paths:
        original = ROOT / name
        require(not original.is_symlink() and original.is_file(), "源码路径异常 " + name)
        target = output / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(original, target)


def prepare(sdk, fmdb, output, device=False):
    output = output.resolve()
    require(not output.exists() and ROOT not in output.parents, "请使用仓库外尚不存在的隔离目录")
    require(all(not (p / ".git").exists() for p in output.parents), "含厂商资料的构建目录不得位于 Git 工作区")
    expected = verify_vendor(sdk)
    apps = locked_apps(ROOT)
    if device:
        require(registered(apps, expected), "锁定契约还未完整登记 iOS 百川查询与回调，不能启用设备联调")
    output.mkdir(mode=0o700, parents=True)
    (output / ".gitignore").write_text("*\n", encoding="utf-8")
    copy_sources(output)
    require(locked_apps(output) == apps, "生成期间契约有变化，请重试")
    vendor = output / "LocalSDK"
    unpack(sdk / ARCHIVE, vendor)
    copy_database(fmdb, vendor)
    if device:
        shutil.copyfile(sdk / V6_FILE, vendor / "Resources" / V6_FILE)
        plist = output / "App/Info.plist"
        plist.write_text(register_return(plist.read_text(encoding="utf-8"), expected, apps), encoding="utf-8")
    spec = output / "local-project.json"
    subprocess.run(["xcodegen", "dump", "--type", "json", "--file", str(spec)], cwd=output, check=True)
    updated = configure_spec(json.loads(spec.read_text(encoding="utf-8")), device)
    spec.write_text(json.dumps(updated, indent=2, ensure_ascii=False), encoding="utf-8")
    subprocess.run(["xcodegen", "generate", "--spec", str(spec)], cwd=output, check=True)
    print("仅 Staging 设备联调工程" if device else "仅设备架构检查，不含 V6 图片、不登记回调、不签名")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", required=True, type=Path, help="百川 iOS 本地目录")
    parser.add_argument("--fmdb", required=True, type=Path, help="含有 2.7.12 提交的 ccgus/fmdb 本地仓库")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--device", action="store_true", help="锁定契约登记完整时生成可供真机联调的隔离工程")
    args = parser.parse_args()
    try:
        os.umask(0o077)
        prepare(args.sdk, args.fmdb, args.output, args.device)
    except (KeyError, TypeError, OSError, ValueError, zipfile.BadZipFile, subprocess.CalledProcessError) as exc:
        print("未生成可用的联调项目", exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
