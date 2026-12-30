#!/usr/bin/env python3
"""Check SDK resources, build targets and privacy declarations without starting the app."""
import argparse
from pathlib import Path
import plistlib
import subprocess

from prepare import LIBS, require


def check_app(app, resources):
    metadata = plistlib.loads((app / "Info.plist").read_bytes())
    require(metadata["CFBundleIdentifier"] == "com.couli.app", "不是凑狸 App")
    mode = metadata["CouliBuildConfiguration"]
    require(mode == ("Staging" if resources else "Release"), "构建配置与检查模式不一致")
    require(metadata["MinimumOSVersion"] == "16.0", "最低系统版本漂移")
    for lib in LIBS:
        forbidden = {lib + ".framework", lib + ".xcframework"}
        require(not any(p.name in forbidden for p in app.rglob("*")), "禁止嵌入静态框架 " + lib)
    bundles = {"ATAuthSDK.bundle", *(lib + "Privacy.bundle" for lib in LIBS)}
    names = {bundle.name for bundle in app.rglob("*.bundle")}
    require(not any(p.name in {"Demo_OC.zip", "Demo_Swift.zip"} for p in app.rglob("*")), "样例不得装包")
    app_manifest = app / "PrivacyInfo.xcprivacy"
    require(app_manifest.is_file(), "App 主清单缺失")
    binary = app / metadata["CFBundleExecutable"]
    require(subprocess.check_output(["xcrun", "lipo", "-archs", str(binary)], text=True).strip() == "arm64",
            "检查目标须为 arm64")
    if not resources:
        require(not names.intersection(bundles), "Release 混入号码认证 SDK 资源")
        raw = binary.read_bytes()
        require(all(marker not in raw for marker in [b"TXCommonHandler", b"TXCustomModel",
                                                     b"NumberAuthBridge", b"NumberAuthAssembly"]),
                "Release 混入隔离适配器")
        print("Release arm64，无号码认证组件和验证代码")
        return
    require(bundles.issubset(names), "号码认证资源缺失")
    for lib in LIBS:
        relative = Path(lib + "Privacy.bundle/PrivacyInfo.xcprivacy")
        require(plistlib.loads((app / relative).read_bytes()) == plistlib.loads((resources / relative).read_bytes()),
                "隐私清单差异 " + lib)
    images = {f.name: f.read_bytes() for f in (resources / "ATAuthSDK.bundle").glob("*.png")}
    require(images and images == {p.name: p.read_bytes() for p in (app / "ATAuthSDK.bundle").glob("*.png")},
            "授权页内置图片与原厂资源不同")
    symbols = subprocess.check_output(["xcrun", "nm", "-jU", str(binary)], text=True)
    for item in ["_OBJC_CLASS_$_TXCommonHandler", "_OBJC_CLASS_$_TXCustomModel",
                 "NumberAuthBridge", "NumberAuthAssembly"]:
        require(item in symbols, "未链接 " + item)
    print("Staging arm64，已链接授权处理、控件和适配器。隐私清单 3 份，授权页图片", len(images), "张")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--resources", type=Path, help="隔离工程的 LocalSDK/Resources。省略时仅检查 Release。")
    args = parser.parse_args()
    check_app(args.app, args.resources)
