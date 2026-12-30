#!/usr/bin/env python3
"""在产生 IPA 的提交上复核本机 Xcode 导出的文件。只读，不签名、不上传、不调用业务服务。"""
from argparse import ArgumentParser
from datetime import datetime, timezone
from hashlib import sha256
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from xml.parsers.expat import ExpatError
import zipfile

import check


def require(valid, message):
    if not valid:
        raise ValueError(message)


def digest(source):
    checksum = sha256()
    for block in iter(lambda: source.read(1024 * 1024), b""):
        checksum.update(block)
    source.seek(0)
    return checksum.hexdigest()


def extract_app(source, folder):
    """只解开当前单一 iPhone App 的 Payload，无符号文件或证书留盘。"""
    with zipfile.ZipFile(source) as archive:
        files = set()
        for item in archive.infolist():
            name = PurePosixPath(item.filename)
            require(not name.is_absolute() and ".." not in name.parts and "\\" not in item.filename,
                    "IPA 存在异常路径")
            if not name.parts or name.parts[0] != "Payload" or (name.parts == ("Payload",) and item.is_dir()):
                continue
            require(name.parts[:2] == ("Payload", "Couli.app"), "Payload 只允许有一个 Couli.app")
            mode = item.external_attr >> 16
            require(stat.S_IFMT(mode) in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG), "应用包存在特殊文件")
            require(name not in files, "应用包内存在重名文件")
            files.add(name)
            target = folder.joinpath(*name.parts)
            if item.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(item) as content, target.open("xb") as out:
                    shutil.copyfileobj(content, out)
                target.chmod(0o700 if mode & 0o111 else 0o600)
        app = folder / "Payload/Couli.app"
        require((app / "Info.plist").is_file(), "缺少 Couli.app/Info.plist")
        return app


def metadata(info, base):
    for key, expected in {
        "CFBundleIdentifier": check.setting(base, "PRODUCT_BUNDLE_IDENTIFIER"),
        "CFBundleExecutable": "Couli",
        "CFBundleDisplayName": "凑狸",
        "CFBundleShortVersionString": check.setting(base, "MARKETING_VERSION"),
        "CFBundleVersion": check.setting(base, "COULI_BUILD_NUMBER"),
        "CouliAppStoreID": check.setting(base, "COULI_APP_STORE_ID"),
        "CouliBuildConfiguration": "Release",
        "MinimumOSVersion": "16.0",
        "UIDeviceFamily": [1],
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "DTPlatformName": "iphoneos",
    }.items():
        require(expected and info.get(key) == expected, f"{key} 与当前发行配置不符")
    require(re.fullmatch(r"iphoneos[0-9]+(?:\.[0-9]+)*", info.get("DTSDKName", "")), "需要真机 SDK")


def distribution(entitlements, profile, team, bundle, now):
    require(team and bundle and profile.get("TeamIdentifier") == [team], "描述文件的团队不符")
    require("iOS" in profile.get("Platform", []), "描述文件未声明 iOS")
    require("ProvisionedDevices" not in profile and profile.get("ProvisionsAllDevices", False) is False,
            "不接受指定设备或企业分发的描述文件")
    for name, value in [("签名", entitlements), ("描述文件", profile.get("Entitlements"))]:
        require(isinstance(value, dict), f"{name}缺少权限声明")
        require(value.get("get-task-allow") is False, f"{name}必须明确禁用调试")
        require(value.get("beta-reports-active") is True, f"{name}缺少 App Store 分发声明")
        require(value.get("application-identifier") == f"{team}.{bundle}", f"{name}与 App 标识不匹配")
        require(value.get("com.apple.developer.team-identifier") == team, f"{name}与开发者团队不匹配")
    start, end = profile.get("CreationDate"), profile.get("ExpirationDate")
    require(isinstance(start, datetime) and isinstance(end, datetime) and start <= now < end,
            "描述文件未生效或已过期")


def call(*args):
    """只把步骤名带入错误报告，避免输出证书或描述文件原文。"""
    result = subprocess.run(args, cwd=check.ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    require(result.returncode == 0, f"{Path(args[0]).name} 检查失败，状态码 {result.returncode}")
    return result.stdout


def inspect_app(app):
    base = check.read("App/Config/Base.xcconfig")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    metadata(info, base)
    team = check.setting(base, "DEVELOPMENT_TEAM")
    require(re.fullmatch("[A-Z0-9]{10}", team), "缺少有效的开发者团队配置")
    call("codesign", "--verify", "--deep", "--strict", "-R",
         f'=anchor apple generic and certificate leaf[subject.OU] = "{team}"', app)
    entitlements = plistlib.loads(call("codesign", "-d", "--entitlements", ":-", app))
    profile = plistlib.loads(call("security", "cms", "-D", "-i", app / "embedded.mobileprovision"))
    distribution(entitlements, profile, team, info["CFBundleIdentifier"],
                 datetime.now(timezone.utc).replace(tzinfo=None))
    for binary in (app / "Couli", app / "Frameworks/Lottie.framework/Lottie"):
        require(call("xcrun", "lipo", "-archs", binary).strip() == b"arm64", f"{binary.name} 不是单一 arm64 架构")
    issues = list(check.bundle_blockers(app))
    require(not issues, "、".join(text for _, text in issues))
    for sdk in ("numberauth", "mobpush"):
        call(sys.executable, "-B", f"tools/{sdk}/check_app.py", app)
    call("tools/ci/release-scan.sh", app)
    return f'{info["CFBundleIdentifier"]} {info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]})'


def verify(path, expected):
    with path.open("rb") as source, tempfile.TemporaryDirectory(prefix="couli-ipa-") as folder:
        actual = digest(source)
        if expected is not None:
            require(actual == expected.lower(), "IPA 与提供的 SHA-256 不符")
        version = inspect_app(extract_app(source, Path(folder)))
    print(f"发行包核对通过  {version}  SHA-256 {actual}")
    issues = list(check.source_blockers())
    for owner, message in issues:
        print(f"暂缓提审  [{owner}] {message}")
    print(f"仍有 {len(issues)} 项提审阻断" if issues else "本地检查通过，仍须核对正式服务、商店资料和审核账号")
    return 1 if issues else 0


def main(args):
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--sha256", help="已留存的 IPA 文件 SHA-256")
    options = parser.parse_args(args)
    try:
        return verify(options.ipa, options.sha256)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, OverflowError, RuntimeError,
            plistlib.InvalidFileException, ExpatError, zipfile.BadZipFile) as error:
        print(f"核对未通过  {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
