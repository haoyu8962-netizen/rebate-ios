#!/usr/bin/env python3
"""在指定模拟器运行一次完整外观检查，保存窗口、系统报告的区域及其对应页面。

示例：python3 tools/testing/appearance-audit.py <模拟器 UDID> dark /tmp/couli-dark
需先生成 Couli.xcodeproj。使用专用测试设备，页面来自调试服务和测试网址。
系统检查失败、场景缺失或附件与日志不一致均返回非零。采集结果放在仓库以外。
"""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
TESTS = ROOT / "UITests/RouteAppearanceTests.swift"
CONTRACT = ROOT / "contracts/snapshot/contracts/routes.json"


def expected_scenes():
    source = TESTS.read_text(encoding="utf-8")
    names = re.findall(r'try inspect\(app, "([a-zA-Z0-9]+)",', source)
    if not names or len(set(names)) != len(names) or len(names) != source.count("try inspect("):
        raise ValueError("外观场景标识必须唯一且使用字面量")
    return sorted(names)


def counts_from_log(lines):
    counts = {}
    scene = None
    for line in lines:
        if "Test Case '" in line and " started" in line:
            scene = None
        capture = re.search(r"Added attachment named 'scene-([a-zA-Z0-9]+)'", line)
        if capture:
            scene = capture[1]
            if scene in counts:
                raise ValueError("同一场景重复截图 " + scene)
            counts[scene] = 0
        elif " : Contrast failed" in line or " : Contrast nearly passed" in line:
            if scene is None:
                raise ValueError("对比度报告缺少对应窗口")
            counts[scene] += 1
    return counts


def copy_png(item, source, target):
    name = item["exportedFileName"]
    if Path(name).name != name:
        raise ValueError("附件名称异常")
    with (source / name).open("rb") as stream:
        if stream.read(8) != b"\x89PNG\r\n\x1a\n":
            raise ValueError("截图附件不是 PNG")
    shutil.copyfile(source / name, target)


def collect(source, out):
    manifest = json.loads((source / "manifest.json").read_text(encoding="utf-8"))
    counts = {}
    for case in manifest:
        if not case["testIdentifier"].startswith("RouteAppearanceTests/"):
            continue
        current = None
        previous = None
        # xcresult 对采集截图和错误附件分组，清单顺序不等于页面出现顺序。
        # 同一错误的 App/Element 时间相同，稳定排序保留其先后关系。
        relevant = (item for item in case["attachments"] if item["suggestedHumanReadableName"].startswith(
            ("scene-", "App Screenshot_", "Element Screenshot_")))
        for item in sorted(relevant, key=lambda item: item["timestamp"]):
            label = item["suggestedHumanReadableName"]
            capture = re.match(r"scene-([a-zA-Z0-9]+)_", label)
            if capture:
                current = capture[1]
                if current in counts:
                    raise ValueError("结果中有重复场景 " + current)
                counts[current] = 0
                copy_png(item, source, out / (current + "View.png"))
            elif label.startswith("Element Screenshot_"):
                if not current or not previous or not previous["suggestedHumanReadableName"].startswith("App Screenshot_"):
                    raise ValueError("审计区域缺少对应的 App 截图")
                counts[current] += 1
                for asset, kind in ((item, "Element"), (previous, "App")):
                    copy_png(asset, source, out / (current + kind + str(counts[current]) + ".png"))
            previous = item
    return counts


def route_coverage(routes, scenes):
    result = {}
    for key, route in routes.items():
        if route["kind"] == "h5":
            status = "web-unverified"
        elif key in scenes:
            status = "native" if route["since"]["ios"] else "preview"
        elif key == "InviteLink" and "InviteBackfill" in scenes:
            status = "dispatch"
        elif key == "HomePreview" and route.get("debug_only"):
            status = "debug-only"
        elif key in {"InvitedFriends", "LevelUpgrade"} and route["since"]["ios"] is None:
            status = "unavailable"
        else:
            status = "missing"
        result[key] = status
    return result


def report(output, theme, test_ok):
    source = output / "attachments"
    shots = output / "scenes"
    shots.mkdir()
    observed = collect(source, shots)
    with (output / "xcodebuild.log").open(encoding="utf-8", errors="replace") as log:
        expected = counts_from_log(log)
    routes = json.loads(CONTRACT.read_text(encoding="utf-8"))["routes"]
    coverage = route_coverage(routes, observed)
    checks = {
        "xcodebuild": test_ok,
        "complete": sorted(observed) == expected_scenes(),
        "logMatchesAttachments": observed == expected,
        "nativeRoutesAccountedFor": "missing" not in coverage.values(),
        "zeroFindings": bool(observed) and not any(observed.values()),
    }
    summary = {
        "appearance": theme,
        "checks": checks,
        "sceneCounts": observed,
        "logCounts": expected,
        "missingScenes": sorted(set(expected_scenes()) - set(observed)),
        "routeStatus": coverage,
        "totals": dict(Counter(coverage.values())),
    }
    (output / "report.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(theme, len(observed), "个窗口，系统标出", sum(observed.values()), "处")
    print("正式网页需要另行验收，调试预览不代表已开放。")
    for key, passed in checks.items():
        if not passed:
            print("未通过", key)
    return 0 if all(checks.values()) else 1


def run(args):
    output = args.output.resolve()
    if output == ROOT or ROOT in output.parents:
        raise ValueError("请选择仓库外的空输出目录")
    output.mkdir(parents=True)
    device = args.udid
    subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True)
    command = ["xcrun", "simctl", "ui", device, "appearance"]
    original = subprocess.check_output(command, text=True).strip()
    if original not in ("light", "dark"):
        raise ValueError("不能确定模拟器当前外观")
    command_line = [
        "xcodebuild", "test", "-project", "Couli.xcodeproj", "-scheme", "Couli", "-configuration", "Debug",
        "-destination", "platform=iOS Simulator,id=" + device, "-parallel-testing-enabled", "NO",
        "-resultBundlePath", str(output / "contrast.xcresult"),
        "-only-testing:CouliUITests/RouteAppearanceTests",
    ]
    if args.derived_data:
        command_line.extend(["-derivedDataPath", str(args.derived_data.resolve())])
    env = dict(os.environ, TEST_RUNNER_COULI_CONTRAST_AUDIT="1", TEST_RUNNER_COULI_AUDIT_SYSTEM_THEME="1")
    try:
        subprocess.run(command + [args.theme], check=True)
        if subprocess.check_output(command, text=True).strip() != args.theme:
            raise RuntimeError("切换外观失败")
        with (output / "xcodebuild.log").open("wb") as log:
            result = subprocess.run(command_line, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
    finally:
        subprocess.run(command + [original], check=True)
    subprocess.run([
        "xcrun", "xcresulttool", "export", "attachments", "--path", str(output / "contrast.xcresult"),
        "--output-path", str(output / "attachments"),
    ], check=True, stdout=subprocess.DEVNULL)
    return report(output, args.theme, result.returncode == 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("udid")
    parser.add_argument("theme", choices=["light", "dark"])
    parser.add_argument("output", type=Path)
    parser.add_argument("--derived-data", type=Path)
    try:
        sys.exit(run(parser.parse_args()))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, RuntimeError) as error:
        print("外观检查未能完整执行", error, file=sys.stderr)
        sys.exit(2)
