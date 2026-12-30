#!/usr/bin/env python3
"""Build a separate unsigned iOS SDK validation project. Does not run vendor code."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import stat
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
BASENAME = "numberAuthSDK_APP_iOS_v2.14.20_operator_ui_log_static"
FINGERPRINT = "d94d7c7a8fbbf0012c6df856e1077fed391f0301531823d9c9fbf885498f100c"
LIBS = ("ATAuthSDK", "YTXOperators", "YTXMonitor")
SLICES = {"ios-arm64", "ios-arm64_x86_64-simulator"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def extract(archive, destination):
    """Read only the three pinned XCFrameworks. Exclude demo archives and developer-local files."""
    prefix = BASENAME + "/SDK/xcframeworks/"
    with archive.open("rb") as source:
        require(hashlib.sha256(source.read()).hexdigest() == FINGERPRINT, "号码认证原包与核对记录不符")
        source.seek(0)
        with zipfile.ZipFile(source) as bundle:
            for item in bundle.infolist():
                if item.is_dir() or not item.filename.startswith(prefix):
                    continue
                name = PurePosixPath(item.filename[len(prefix):])
                require(not name.is_absolute() and ".." not in name.parts and "\\" not in item.filename,
                        "SDK 文件路径异常")
                require(not stat.S_ISLNK(item.external_attr >> 16), "不能复制 SDK 符号链接")
                if name.parts[0] not in {lib + ".xcframework" for lib in LIBS} or name.name.startswith("."):
                    continue
                target = destination / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as output:
                    output.write(bundle.read(item))


def collect_resources(destination):
    """Keep vendor declarations separate from Couli's own application manifest."""
    resources = destination / "Resources"
    resources.mkdir()
    for lib in LIBS:
        xc = destination / (lib + ".xcframework")
        slices = plistlib.loads((xc / "Info.plist").read_bytes())["AvailableLibraries"]
        require({item["LibraryIdentifier"] for item in slices} == SLICES, "缺少已验证的设备或模拟器切片")
        declared = {}
        for shard in SLICES:
            source = xc / shard / (lib + ".framework")
            require((source / lib).stat().st_size > 0, "缺少 SDK 代码")
            raw = (source / "PrivacyInfo.xcprivacy").read_bytes()
            manifest = plistlib.loads(raw)
            require(manifest.get("NSPrivacyTracking") is False and manifest["NSPrivacyAccessedAPITypes"],
                    "厂商隐私清单变动，须复核")
            declared[shard] = raw
        require(len(set(declared.values())) == 1, "厂商两端隐私清单不一致")
        target = resources / (lib + "Privacy.bundle")
        target.mkdir()
        (target / "PrivacyInfo.xcprivacy").write_bytes(declared["ios-arm64"])
    base = destination / "ATAuthSDK.xcframework"
    bundle = "ATAuthSDK.framework/ATAuthSDK.bundle"
    copies = [{f.relative_to(base / s / bundle): f.read_bytes()
               for f in (base / s / bundle).rglob("*") if f.is_file()} for s in sorted(SLICES)]
    require(copies[0] and copies[0] == copies[1], "授权页资源与模拟器切片不一致")
    shutil.copytree(base / "ios-arm64" / bundle, resources / "ATAuthSDK.bundle")


def copy_sources(output, with_tests):
    paths = subprocess.check_output([
        "git", "-C", str(ROOT), "ls-files", "-z", "--", "App", "AppTests", "UITests", "Packages",
        "Resources", "tools/ci", "project.yml", "contracts", "specs", "contract.lock",
    ]).decode().strip("\0").split("\0")
    require(paths and "project.yml" in paths, "缺少 iOS 工程")
    for name in paths:
        original = ROOT / name
        require(not original.is_symlink() and original.is_file(), "源码路径异常 " + name)
        target = output / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(original, target)
    dirs = {"shared": "LocalSDK/Native"}
    dirs.update({"tests": "AppTests/NumberAuth"} if with_tests else {"native": "LocalSDK/Native"})
    for directory, path in dirs.items():
        for source in sorted((ROOT / "tools/numberauth" / directory).glob("*.swift")):
            require(not source.is_symlink() and source.is_file(), "号码认证源码异常")
            target = output / path / source.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)


def configure(spec, with_tests=False):
    app = spec["targets"]["Couli"]
    app["sources"].append({"path": "LocalSDK/Native"})
    if with_tests:
        return spec
    app["sources"].append({"path": "LocalSDK/Resources"})
    base = app["settings"]["base"]
    base["CODE_SIGNING_ALLOWED"] = False
    base["OTHER_LDFLAGS"] = ("$(inherited) -ObjC -lc++ -lz -framework SystemConfiguration "
                             "-framework CoreTelephony -framework Security -weak_framework Network")
    app["settings"]["configs"]["Staging"]["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] += " COULI_CARRIER_LINK"
    for lib in LIBS:
        app["dependencies"].append({"framework": "LocalSDK/" + lib + ".xcframework", "embed": False})
    return spec


def prepare(archive, output, with_tests=False):
    output = output.resolve()
    require(not output.exists() and ROOT.resolve() not in output.parents, "选择仓库外、尚不存在的隔离目录")
    require(all(not (p / ".git").exists() for p in output.parents), "不要将 SDK 复制到 Git 工作区")
    output.mkdir(mode=0o700, parents=True)
    (output / ".gitignore").write_text("*\n")
    if not with_tests:
        extract(archive, output / "LocalSDK")
        collect_resources(output / "LocalSDK")
    copy_sources(output, with_tests)
    spec = output / "local-project.json"
    subprocess.run(["xcodegen", "dump", "--type", "json", "--file", str(spec)], cwd=output, check=True)
    updated = configure(json.loads(spec.read_text(encoding="utf-8")), with_tests)
    spec.write_text(json.dumps(updated, indent=2, ensure_ascii=False), encoding="utf-8")
    subprocess.run(["xcodegen", "generate", "--spec", str(spec)], cwd=output, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--archive", type=Path)
    mode.add_argument("--logic-tests", action="store_true")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    prepare(args.archive, args.output, args.logic_tests)
