"""凑狸联调。只在本机的独立 iOS 模拟器中运行合成样例。"""
from argparse import ArgumentParser
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import uuid

BASE = Path(__file__).resolve().parent
BUNDLE = "com.couli.localchecks.sample"
DEVICE_NAME = "凑狸联调（本地样例）"
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
PREFERRED = ("com.apple.CoreSimulator.SimRuntime.iOS-27-3", "com.apple.CoreSimulator.SimRuntime.iOS-26-5")


def ensure(value, message):
    if not value:
        raise ValueError(message)


def run(*args, extra=None, timeout=120):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SIMCTL_CHILD_")}
    if extra:
        env.update(extra)
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True,
                          text=True, timeout=timeout, env=env).stdout.strip()


def sim(*args, **kwargs):
    return run("/usr/bin/xcrun", "simctl", *args, **kwargs)


def supported_runtimes():
    entries = json.loads(sim("list", "runtimes", "--json"))["runtimes"]
    available = {item["identifier"] for item in entries if item.get("isAvailable")}
    return [identifier for identifier in PREFERRED if identifier in available]


def existing_device(card, runtimes):
    ensure(card.is_file() and not card.is_symlink(), "无法读取专用模拟器记录。请保留原文件以便核对。")
    record = json.loads(card.read_text(encoding="utf-8"))
    ensure(isinstance(record, dict), "无法识别专用模拟器记录。")
    runtime, udid = record["runtime"], record["udid"]
    ensure(isinstance(udid, str) and str(uuid.UUID(udid)) == udid.lower(), "专用模拟器编号无效。")
    ensure(runtime in runtimes, "之前使用的 iOS 模拟器系统不可用，请先在 Xcode 中恢复该系统。")
    available = json.loads(sim("list", "devices", "--json"))["devices"]
    for item in available.get(runtime, []):
        if (item["udid"] == udid and item["name"] == DEVICE_NAME
                and item.get("deviceTypeIdentifier") == DEVICE_TYPE and item.get("isAvailable")):
            return udid
    raise ValueError("没有找到原来的「凑狸联调（本地样例）」设备。已保留记录，请先核对模拟器。")


def dedicated_device(*, create):
    folder = Path.home() / "Library" / "Application Support" / "CouliLocalCheckPreview1"
    card = folder / "device.json"
    ensure(not folder.is_symlink(), "专用模拟器记录目录不应使用链接。")
    if card.exists() or card.is_symlink():
        return existing_device(card, supported_runtimes())
    ensure(create, "请先运行「启动凑狸联调」，在「本次记录」里导出样例。")
    runtimes = supported_runtimes()
    ensure(runtimes, "这台 Mac 需要 Xcode 和 iOS 27.3 或 26.5 模拟器。")
    runtime = runtimes[0]
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    print("首次运行会创建一台独立的 iPhone 17 模拟器。", flush=True)
    udid = sim("create", DEVICE_NAME, DEVICE_TYPE, runtime)
    ensure(str(uuid.UUID(udid)) == udid.lower(), "未取得有效模拟器编号。")
    with card.open("x", encoding="utf-8") as target:
        target.write(json.dumps(dict(udid=udid, runtime=runtime), indent=2) + "\n")
    return udid


def check_payload():
    package = BASE / "LocalCheckSimulator.zip"
    fields = (BASE / "LocalCheckSimulator.sha256").read_text().split()
    ensure(len(fields) == 2 and fields[1] == package.name, "校验文件需要与体验包配套。")
    expected = fields[0]
    ensure(re.fullmatch("[0-9a-f]{64}", expected), "校验文件格式不正确。")
    ensure(hashlib.sha256(package.read_bytes()).hexdigest() == expected, "模拟器应用校验未通过。请重新解压完整体验包。")
    return package


def install(device, package):
    with tempfile.TemporaryDirectory(prefix="couli-check-") as directory:
        run("/usr/bin/ditto", "-x", "-k", str(package), directory)
        app = Path(directory) / "LocalCheck.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        for key, target in {"DTPlatformName": "iphonesimulator", "CFBundleIdentifier": BUNDLE,
                            "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"}.items():
            ensure(info.get(key) == target, "联调包信息不符合预期 " + key)
        extensions = app / "PlugIns"
        ensure([p.name for p in extensions.iterdir()] == ["LocalEcho.appex"],
               "联调包只能带样例回显扩展。")
        ext = plistlib.loads((extensions / "LocalEcho.appex" / "Info.plist").read_bytes())
        ensure(ext["CFBundleIdentifier"] == BUNDLE + ".echo", "样例回显标识不符。")
        ensure(not list(app.rglob("*.xctest")), "不能安装含测试套件的应用。")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app))
        sim("install", device, str(app))


def reveal(device, show):
    try:
        root = Path(sim("get_app_container", device, BUNDLE, "data")).resolve(strict=True)
    except subprocess.CalledProcessError as exc:
        raise ValueError("请先运行启动脚本，在「本次记录」里导出样例。") from exc
    folder = root / "Library" / "Application Support" / "LocalCheck"
    ensure(folder.resolve() == folder, "检测到目录链接，停止定位文件。")
    for name in ["LocalCheck.json", "LocalCheck.csv"]:
        path = folder / name
        ensure(not path.is_symlink() and path.is_file(), "请先运行检查，在「本次记录」中导出两份文件。")
    if show:
        run("/usr/bin/open", "-R", str(folder / "LocalCheck.csv"))
    print("样例结果目录", folder)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--headless", action="store_true", help="只供本机自测，不打开窗口")
    parser.add_argument("--results", action="store_true", help="在 Finder 中定位已导出的两份样例文件")
    options = parser.parse_args()
    package = None if options.results else check_payload()
    ensure(run("/usr/sbin/sysctl", "-n", "hw.optional.arm64") == "1", "仅支持 Apple 芯片 Mac。")
    device = dedicated_device(create=not options.results)
    print("正在启动独立的 iPhone 模拟器。", flush=True)
    sim("bootstatus", device, "-b", timeout=240)
    if options.results:
        return reveal(device, not options.headless)
    if not options.headless:
        simulator = Path(run("/usr/bin/xcode-select", "-p")) / "Applications/Simulator.app"
        run("/usr/bin/open", "-a", str(simulator), "--args", "-CurrentDeviceUDID", device)
    install(device, package)
    sim("launch", "--terminate-running-process", device, BUNDLE)
    print("请在「凑狸联调（本地样例）」窗口点「运行本地检查」。")
    print("系统分享面板中只选「凑狸样例回显」。不要把样例发给他人。")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        print("启动失败，请检查 Xcode 与 iOS 模拟器是否可用。", file=sys.stderr)
        print(exc.stderr.strip()[-600:], file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, KeyError, TypeError, EOFError, subprocess.TimeoutExpired) as exc:
        print(f"无法继续  {exc}", file=sys.stderr)
        sys.exit(1)
