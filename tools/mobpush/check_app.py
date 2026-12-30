#!/usr/bin/env python3
"""Compare a compiled app to the staged inputs. Never loads or launches vendor code."""
import argparse
from pathlib import Path
import plistlib
import subprocess
from prepare import PINS, require

MARKERS = ["StagedPushSource", "MobPushAssembly", "MobDriver", "MinimalPushPrivacy",
           "MobPushNetworkDidRegister", "isSocietyPlatformDataEnable", "isDeviceNetInfoEnable"]
SWITCHES = [
    "isLocInfoEnable", "isWiFiInfoEnable", "isWInfoEnable", "isIdfvEnable", "isIvStrEnable",
    "isIdfaEnable", "isIStrEnable", "isIpEnable", "isIInfoEnable", "isSocietyPlatformDataEnable",
    "isDeviceNetInfoEnable", "isScreenInfoEnable", "kbiAtAir",
]


def verify_app(app, resources):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    expected = "Staging" if resources else "Release"
    require(info["CouliBuildConfiguration"] == expected, "不是待核对的构建配置")
    require(info["CFBundleIdentifier"] == "com.couli.app" and info["MinimumOSVersion"] == "16.0",
            "标识符或最低系统变化")
    require(not set(info).intersection({"MOBAppKey", "MOBAppSecret", "MobAppKey", "MobAppSecret"}),
            "不应打包厂商设置")
    require((app / "PrivacyInfo.xcprivacy").is_file(), "缺主清单")
    for path in app.rglob("*"):
        if path.suffix in (".framework", ".xcframework", ".appex"):
            require(path.stem not in PINS and "MobPush" not in path.stem, "不可嵌入静态库或通知扩展")
    names = {p.name for p in app.rglob("*.bundle")}
    expected_bundles = {"MobPush.bundle", *(name + "Privacy.bundle" for name in PINS)}
    exe = app / info["CFBundleExecutable"]
    archs = subprocess.check_output(["xcrun", "lipo", "-archs", str(exe)], text=True).strip().split()
    require("arm64" in archs, "缺 arm64")
    binary = exe.read_bytes()
    if not resources:
        require(not names.intersection(expected_bundles), "Release 发现推送资源")
        require(not any(value.encode() in binary for value in MARKERS), "Release 发现隔离推送模块")
        print("Release 无 MobPush 工程资源与适配器")
        return
    require(expected_bundles <= names, "推送资源不全")
    for name in PINS:
        path = Path(name + "Privacy.bundle/PrivacyInfo.xcprivacy")
        require(plistlib.loads((app / path).read_bytes()) == plistlib.loads((resources / path).read_bytes()),
                "声明变化 " + name)
    original = resources / "MobPush.bundle"
    files = [file.relative_to(original) for file in original.rglob("*") if file.is_file()]
    require(files, "缺少原厂资源")
    for path in files:
        first, second = (base / "MobPush.bundle" / path for base in [app, resources])
        require(first.is_file(), "缺资源 " + path.name)
        if path.suffix in {".strings", ".plist"} and first.read_bytes() != second.read_bytes():
            require(plistlib.loads(first.read_bytes()) == plistlib.loads(second.read_bytes()), "配置差异 " + path.name)
        else:
            require(first.read_bytes() == second.read_bytes(), "资源不一致 " + path.name)
    symbols = subprocess.check_output(["xcrun", "nm", "-arch", "arm64", "-jU", str(exe)], text=True)
    for name in ["_OBJC_CLASS_$_MobPush", "_OBJC_CLASS_$_MobSDK", "StagedPushSource", "MinimalPushPrivacy"]:
        require(name in symbols, "缺少符号 " + name)
    for switch in SWITCHES:
        require(switch.encode() in binary, "未编入隐私代理 " + switch)
    print(expected, ",".join(archs), "主库及两个依赖，3 份独立清单，资源", len(files), "份，隐私代理选择器", len(SWITCHES), "个")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--resources", type=Path, help="独立工程 LocalSDK/Resources，省略时只检查 Release")
    args = parser.parse_args()
    verify_app(args.app, args.resources)
