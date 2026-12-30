#!/usr/bin/env python3
"""Generate an unsigned compile-only MobPush staging project or a vendor-free XCTest project."""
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
SDK = ROOT / "tools/mobpush"
PINS = {
    "MobPush": ("MobPush_For_iOS_v4.5.2.zip", "345dc06d1a2e3f00a9478ec4a7dbb1bf25558c976697ae5550d2856be1cb2630"),
    "MOBFoundation": ("MOBFoundation_For_iOS_v20260828.zip",
                      "102bff9baa73a6b8ef9be49f05916e62dcd6c16cd71e91847340b1a65229767f"),
    "FlyVerifyCSDK": ("FlyVerifyCSDK_For_iOS_20260917.zip",
                      "c473a40577d9916d0623109b9f8ad6cdc1f45d04e82af7f8383b62da6ba4f2b7"),
}
SLICES = {"ios-arm64", "ios-arm64_x86_64-simulator"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def extract(directory, target):
    for name, (basename, expected) in PINS.items():
        archive = directory / basename
        require(archive.is_file() and not archive.is_symlink(), "缺少独立原包 " + basename)
        with archive.open("rb") as raw:
            require(hashlib.sha256(raw.read()).hexdigest() == expected, "原包未通过核对 " + name)
            raw.seek(0)
            with zipfile.ZipFile(raw) as source:
                for entry in source.infolist():
                    path = PurePosixPath(entry.filename)
                    require(not path.is_absolute() and ".." not in path.parts and "\\" not in entry.filename,
                            "SDK 文件名异常")
                    if entry.is_dir() or path.name.startswith(".") or path.parts[0] != name:
                        continue
                    if path.parts[1] == name + ".xcframework":
                        destination = target
                    elif name == "MobPush" and path.parts[1] == "MobPush.bundle":
                        destination = target / "Resources"
                    else:
                        continue
                    require(not stat.S_ISLNK(entry.external_attr >> 16), "不复制符号链接")
                    output = destination.joinpath(*path.parts[1:])
                    output.parent.mkdir(parents=True, exist_ok=True)
                    with output.open("xb") as stream:
                        stream.write(source.read(entry))


def resources(target):
    require((target / "Resources/MobPush.bundle/Root.plist").is_file(), "推送资源缺失")
    for name in PINS:
        package = target / (name + ".xcframework")
        spec = plistlib.loads((package / "Info.plist").read_bytes())
        require({lib["LibraryIdentifier"] for lib in spec["AvailableLibraries"]} == SLICES, "切片变化 " + name)
        data = set()
        for part in SLICES:
            framework = package / part / (name + ".framework")
            require((framework / name).stat().st_size, "缺库 " + name)
            data.add((framework / "PrivacyInfo.xcprivacy").read_bytes())
        require(len(data) == 1, "隐私清单在不同平台不一致 " + name)
        raw = data.pop()
        info = plistlib.loads(raw)
        require(info["NSPrivacyTracking"] is False and not info["NSPrivacyTrackingDomains"]
                and info["NSPrivacyAccessedAPITypes"], "隐私清单需再次审阅 " + name)
        folder = target / "Resources" / (name + "Privacy.bundle")
        folder.mkdir()
        (folder / "PrivacyInfo.xcprivacy").write_bytes(raw)


def copy_file(src, dst):
    require(src.is_file() and not src.is_symlink(), "源文件异常 " + src.name)
    dst.parent.mkdir(parents=True, exist_ok=True)
    require(not dst.exists(), "目标路径重复 " + dst.name)
    shutil.copyfile(src, dst)


def copy_sources(output, linked):
    paths = subprocess.check_output([
        "git", "-C", str(ROOT), "ls-files", "-z", "--", "App", "AppTests", "Packages", "UITests",
        "Resources", "tools/ci", "project.yml", "contracts", "specs", "contract.lock",
    ]).decode().strip("\0").split("\0")
    require("project.yml" in paths, "缺少 iOS 工程")
    for path in paths:
        copy_file(ROOT / path, output / path)
    for group in ("shared", "native" if linked else "tests"):
        folder = "AppTests/MobPush" if group == "tests" else "LocalSDK/Native"
        sources = sorted((SDK / group).glob("*.swift"))
        require(sources, "缺少 " + group)
        for source in sources:
            copy_file(source, output / folder / source.name)


def wire(output, linked):
    """Changes are limited to the generated workspace. Refuse ambiguous or stale anchors."""
    require(output.resolve() != ROOT.resolve(), "仅可在隔离工程接线")

    def replace(name, old, new, folder="App/Sources"):
        path = output / folder / (name + ".swift")
        text = path.read_text(encoding="utf-8")
        require(text.count(old) == 1, "检查接线 " + name)
        path.write_text(text.replace(old, new), encoding="utf-8")

    replace("Privacy/PrivacyController", "        pushStart: @escaping",
            "        stagedPush: StagedPushSource? = nil,\n        pushStart: @escaping")
    replace("Privacy/PrivacyController", "        Self.registerInitSteps(on: gate,",
            "        stagedPush?.bind(to: gate)\n        Self.registerInitSteps(on: gate,")
    # 只在本地联调副本中添加停用回调。正式工程没有此 SDK，也不新增服务入口。
    privacy = "Packages/Core/Sources/Privacy"
    cleanup = "    public var withdrawalCleanup: () -> Void\n"
    replace("PrivacyGate", cleanup, cleanup + "    public var onRenewalDeclined: (() -> Void)?\n", privacy)
    decline = """    public func declinedRenewal() {
        guard effectiveDecision == .consented, stage == .none else { return }
        enterBasicMode()
        initStarted = false
        cycle &+= 1
        deviceWait = nil
        networkRecovery?.stop()
    }"""
    replace("PrivacyGate", decline, decline.replace("        networkRecovery?.stop()",
                                                   "        networkRecovery?.stop()\n        onRenewalDeclined?()"),
            privacy)
    replace("CouliApp", "pushStart: { pushSource.start() }",
            "stagedPush: pushSource as? StagedPushSource,\n            pushStart: { pushSource.start() }")
    replace("CouliApp", "        let permissions = AppPermissions.make()",
            "        let permissions = AppPermissions.make()\n"
            "        permissions.pushChanged = { [weak pushSource] in (pushSource as? StagedPushSource)?.refresh() }")
    replace("CouliApp", "                    AppScenePhases.apply(phase,",
            "                    if phase == .active { (me.pushSource as? StagedPushSource)?.refresh() }\n"
            "                    AppScenePhases.apply(phase,")
    replace("ClientCore/AppPermissions", "    private var requesting = false",
            "    var pushChanged: (() -> Void)?\n    private var requesting = false")
    replace("ClientCore/AppPermissions", "        return await requester.request(",
            '        defer { if permission == "push", liveRequest == id, !Task.isCancelled { pushChanged?() } }\n'
            "        return await requester.request(")
    replace("Me/AppMe", "        push.loggedOut()\n        pushTracker.cancelColdStart()",
            "        (pushSource as? StagedPushSource)?.stop()\n"
            "        push.loggedOut()\n        pushTracker.cancelColdStart()")
    if linked:
        replace("CouliApp", "        return NoPushTokenSource()", "        return MobPushAssembly.make()")


def configure(spec, linked):
    app = spec["targets"]["Couli"]
    app["sources"].append({"path": "LocalSDK/Native"})
    if linked:
        app["sources"].append({"path": "LocalSDK/Resources"})
        base = app["settings"]["base"]
        base["CODE_SIGNING_ALLOWED"] = False
        base["OTHER_LDFLAGS"] = ("$(inherited) -ObjC -lc++ -lz -lsqlite3 -framework UserNotifications "
                                 "-framework WebKit -framework Security -framework CoreGraphics "
                                 "-framework JavaScriptCore")
        app["settings"]["configs"]["Staging"]["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] += " COULI_PUSH_LINK"
        for name in PINS:
            app["dependencies"].append({"framework": "LocalSDK/" + name + ".xcframework", "embed": False})
    return spec


def prepare(vendor, output):
    output = output.resolve()
    require(not output.exists() and ROOT.resolve() not in output.parents, "隔离输出必须是仓库外的新目录")
    require(all(not (p / ".git").exists() for p in output.parents), "不能把厂商文件放入 Git 工作区")
    output.mkdir(mode=0o700, parents=True)
    (output / ".gitignore").write_text("*\n")
    linked = vendor is not None
    if linked:
        extract(vendor, output / "LocalSDK")
        resources(output / "LocalSDK")
    copy_sources(output, linked)
    wire(output, linked)
    project = output / "mobpush-project.json"
    subprocess.run(["xcodegen", "dump", "--type", "json", "--file", str(project)], cwd=output, check=True)
    spec = configure(json.loads(project.read_text(encoding="utf-8")), linked)
    project.write_text(json.dumps(spec, indent=2, ensure_ascii=False), encoding="utf-8")
    subprocess.run(["xcodegen", "generate", "--spec", str(project)], cwd=output, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--archives", type=Path)
    mode.add_argument("--logic-tests", action="store_true")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    prepare(args.archives, args.output)
