#!/usr/bin/env python3
"""在托管机上分开执行 verify.sh 的构建、全套 Debug 测试和按需的视觉复测。"""
import hashlib
import json
import os
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time
from collections import defaultdict
from pathlib import Path
from xml.parsers.expat import ExpatError

VERIFY = Path("tools/ci/verify.sh")
HEARTBEAT = 60
IDLE_LIMIT = 30 * 60  # 超过单例 600 秒和一次普通重试，防止 xcodebuild 卡住耗尽整组时间。
# 分段依赖原脚本的行号。原入口调整后先核对每一步的归属，禁止静默漏掉新增检查。
VERIFY_SHA256 = "2043ff07e35778dd66e45674a23187230f5609ca22330d02c3162668783dccfa"
APP = ("app1", "app2")
UI = ("ui1", "ui2", "ui3", "ui4")
DEBUG = ("packages", *APP, *UI)
VISUAL = {"wallet": (757, 758, 760), "withdraw": (759,), "profile": (766, 767, 768)}

# 仅包装托管作业中的启动步骤。bootstatus 可能先报告 Finished，随后设备已关机。
# 等原设备的运行时恢复后只重启一次。无法确认时保留首次退出码，重试失败则返回第二次的退出码。
HOSTED_BOOT = r'''fix_status_bar() {
    local rc
    fix_status_bar_once "$1" && return 0
    rc=$?
    python3 -I -B tools/ci/hosted-verify.py wait-runtime "${1##*id=}" || return "$rc"
    RESULTS+=("INFO  启动时模拟器已关机（退出 ${rc}），重试一次启动和固定状态栏")
    fix_status_bar_once "$1"
}

fix_status_bar_once() {
'''


def require(condition, message):
    if not condition:
        raise ValueError(message)


def mounted_bundle(info, runtime):
    # 运行时被重新挂载时，simctl 可能还列着可用的设备，甚至保留已失效的 bundlePath。
    matches = [r for r in info["runtimes"] if r["identifier"] == runtime]
    require(len(matches) <= 1, "同一运行时有多条记录")
    if matches and matches[0]["isAvailable"] is True:
        bundle = Path(matches[0]["bundlePath"])
        require(bundle.is_absolute(), "运行时路径无效")
        try:
            with (bundle / "Contents/Info.plist").open("rb") as f:
                metadata = plistlib.load(f)
                if isinstance(metadata, dict) and metadata.get("CFBundleIdentifier") == runtime:
                    return bundle
        except (OSError, plistlib.InvalidFileException, ExpatError):
            pass
    return None


CRYPTEX = ("Patchable Cryptex Disk Image", "Cryptex Disk Image")


def registrations(runtime, build=None):
    # 刚登记、还没挂载的运行时可能没有 runtimeIdentifier，给出 build 时一并算上。
    data = subprocess.check_output(["xcrun", "simctl", "runtime", "list", "-j"], timeout=30)
    return [r for r in json.loads(data).values()
            if r.get("runtimeIdentifier") == runtime or (build is not None and r.get("build") == build)]


def export_runtime(directory):
    """导出 iOS 26.5 映像，返回映像路径和 build。失败时留下输出末尾，不然托管机上看不到原因。"""
    try:
        export = subprocess.run(["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", "26.5",
                                 "-architectureVariant", "arm64", "-exportPath", directory],
                                check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20 * 60)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        lines = (exc.stdout or b"").decode(errors="replace").replace("\r", "\n").splitlines()
        print("\n".join(lines[-40:]), flush=True)
        raise
    images = [p for p in Path(directory).rglob("*.dmg")
              if p.is_file() and not p.is_symlink() and p.stat().st_size > 100 * 1024 * 1024]
    require(len(images) == 1, f"iOS 26.5 导出目录应有一个运行时映像，实际 {len(images)} 个")
    builds = set(re.findall(r"iOS 26\.5 (?:Simulator )?\(([0-9A-Za-z]+)\)", export.stdout.decode(errors="replace")))
    require(len(builds) == 1, f"无法从导出输出唯一确认 iOS 26.5 的 build：{sorted(builds)}")
    return images[0], builds.pop()


def clear_export_registration(runtime, build, before):
    # 即使用 -exportPath，Xcode 也可能同时登记 MobileAsset。它的映像文件还在时，simdiskimaged 会再次登记，
    # 随后的 add 会因重复而失败。删除可能推迟，也可能只删登记、留下映像（退出 30），所以不看 delete 的退出码，
    # 反复核对到登记和映像都消失。做法同 actions/runner-images#15416。
    images, quiet = set(), 0
    for attempt in range(31):
        if attempt:
            time.sleep(10)
        entries = registrations(runtime, build)
        require(all(e.get("build") == build and e["identifier"] not in before for e in entries),
                "未确认运行时登记来自本次导出，保持原状")
        images.update(e[key] for e in entries if e.get("kind") in CRYPTEX
                      for key in ("path", "parentImagePath") if e.get(key))
        left = [p for p in sorted(images) if subprocess.run(["sudo", "-n", "test", "-e", p]).returncode == 0]
        # 登记可能比导出命令晚到，连续两次都查不到才算清空。
        quiet = 0 if entries or left else quiet + 1
        if quiet == 2:
            return
        for entry in entries:
            if entry.get("deletable") is True and entry.get("kind") in CRYPTEX:
                print(f"撤回导出时自动登记的 iOS 26.5 ({build}) - {entry['identifier']}", flush=True)
                subprocess.run(["xcrun", "simctl", "runtime", "delete", entry["identifier"]])
        if left and not entries and attempt % 3 == 2:
            subprocess.run(["xcrun", "simctl", "runtime", "scan-and-mount"])
    raise ValueError(f"导出时自动登记的 iOS 26.5 仍然存在：登记 {entries}，映像 {left}")


def settle_runtime(runtime, build):
    # 像重启机器一样让 simdiskimaged 重读登记并重新挂载。晚到的重复登记在这里就会暴露，不留到测试中途才关掉模拟器。
    subprocess.run(["sudo", "-n", "launchctl", "kickstart", "-k",
                    "system/com.apple.CoreSimulator.simdiskimaged"], check=True)
    entries = []
    for _ in range(12):
        time.sleep(10)
        try:
            entries = registrations(runtime, build)
            if (len(entries) == 1 and entries[0].get("runtimeIdentifier") == runtime and entries[0]["build"] == build
                    and entries[0]["kind"] == "Disk Image" and entries[0]["state"] == "Ready"
                    and runtime_mounted(runtime)):
                return entries
        except (subprocess.SubprocessError, json.JSONDecodeError) as exc:
            print(f"重启运行时服务后暂时查不到登记：{exc}", flush=True)
    raise ValueError(f"iOS 26.5 没有在 120 秒内只剩一条就绪的普通磁盘映像：{entries}")


def runtime_mounted(runtime):
    info = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"], timeout=30))
    return mounted_bundle(info, runtime)


def install_runtime(runtime):
    # Apple 191574717，actions/runner-images#15416。仅在临时托管机缺少目标运行时时安装。
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
            and runtime == "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "仅支持在 GitHub 托管机安装 iOS 26.5")
    # 后面要用管理员权限核对映像、重启服务。先确认能用，别等下载完 8.5 GB 才失败。
    subprocess.run(["sudo", "-n", "true"], check=True)
    before = set(json.loads(subprocess.check_output(["xcrun", "simctl", "runtime", "list", "-j"], timeout=30)))
    with tempfile.TemporaryDirectory() as directory:
        image, build = export_runtime(directory)
        clear_export_registration(runtime, build, before)
        # 使用默认的签名验证和同步挂载。
        subprocess.run(["xcrun", "simctl", "runtime", "add", str(image)], check=True)
    return settle_runtime(runtime, build)


def prepare_runtime(runtime):
    entries = registrations(runtime) or install_runtime(runtime)
    require(len(entries) == 1, f"iOS 26.5 运行时登记应有一条，实际 {len(entries)} 条")
    entry = entries[0]
    print(f"iOS 26.5 {entry['build']} · {entry['kind']} · {entry['state']}", flush=True)
    require(entry["state"] == "Ready", "iOS 26.5 运行时尚未就绪")
    require(runtime_mounted(runtime), "无法确认 iOS 26.5 运行时的可用性和标识")


def wait_for_runtime(udid):
    """只在首次启动失败后调用。两次都能读到同一个运行时，才用掉唯一一次重试。"""
    start = time.monotonic()
    deadline = start + 120
    runtime = previous = None
    while (remaining := deadline - time.monotonic()) > 0:
        data = subprocess.check_output(["xcrun", "simctl", "list", "-j"], timeout=min(15, remaining))
        info = json.loads(data)
        devices = [(key, d) for key, group in info["devices"].items() for d in group if d["udid"] == udid]
        require(len(devices) == 1, "无法唯一确认目标模拟器")
        key, device = devices[0]
        require(device["state"] == "Shutdown" and runtime in (None, key), "设备不是关机状态或运行时已改变")
        current = mounted_bundle(info, key) if device["isAvailable"] is True else None
        now = time.monotonic()
        if now >= deadline:
            break
        if current and current == previous:
            print(f"已确认原设备关机且运行时可用，等待 {now - start:.1f} 秒", file=sys.stderr)
            return
        if not current and (runtime is None or previous):
            print("模拟器运行时暂不可用，等待重新挂载", file=sys.stderr)
        runtime, previous = key, current
        time.sleep(min(3, deadline - now))
    raise ValueError("120 秒内未确认原设备及运行时可用")


def fingerprint(cases):
    return hashlib.sha256("\n".join(sorted(cases)).encode()).hexdigest()


def plan(enumeration, wallet, profile):
    """按整个测试类均衡分配，包按目标全选。只把选择器、用例数和摘要传给下一台机器。"""
    require(enumeration["errors"] == [], "Xcode 枚举出错")
    (suite,) = enumeration["values"]
    require(not suite["disabledTests"], "存在停用的测试")
    groups = defaultdict(list)
    for test in suite["enabledTests"]:
        ident = test["identifier"]
        require(re.fullmatch(r"\w+/\w+(/\w+\(\))?", ident), "无法识别的测试标识")
        target, cls, *method = ident.split("/")
        selector = f"{target}/{cls}" if target in ("CouliTests", "CouliUITests") else target
        # 没有列出方法的基类也加入选择器。若实际跑出了未枚举的方法，结果比对会报错。
        group = groups[selector]
        if method:
            group.append(ident)

    selectors = {key: [] for key in DEBUG}
    cases = {key: [] for key in DEBUG}
    for key in sorted(groups, key=lambda k: (-len(groups[k]), k)):
        if key.startswith("CouliTests/"):
            part = min(APP, key=lambda p: len(cases[p]))
        elif key.startswith("CouliUITests/"):
            part = min(UI, key=lambda p: len(cases[p]))
        else:
            part = "packages"
        selectors[part].append(key)
        cases[part].extend(groups[key])

    include = []
    for part, ids in cases.items():
        require(ids and len(ids) == len(set(ids)), f"{part} 为空或有重复的用例")
        include.append({"part": part, "select": sorted(selectors[part]),
                        "count": len(ids), "digest": fingerprint(ids)})
    if wallet:
        include.extend([{"part": "wallet"}, {"part": "withdraw"}])
    if profile:
        include.append({"part": "profile"})
    return {"include": include}


def program(entry=None):
    """读取原脚本，不写回。每个作业都在独立检出上生成工程，使用同样的模拟器设置。"""
    raw = VERIFY.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == VERIFY_SHA256, "verify.sh 已变更，须重新核对分段")
    lines = raw.decode().splitlines(keepends=True)
    lines[lines.index("fix_status_bar() {\n")] = HOSTED_BOOT

    def section(first, last):
        return "".join(lines[first - 1:last])

    tail = '        tail -n 60 "$log"\n'
    if entry is None:
        # Xcode 列出的兼容目标可能占满日志末尾。只补充已识别的错误类别。
        lines[lines.index(tail)] = r'''        if [[ "$1" == generated_release_conformance ]]; then
            LC_ALL=C awk '
                /^xcodebuild: error: Unable to find a (device|destination) matching the provided destination specifier/ {
                    print "Xcode | Generated Release 找不到指定的模拟器"; exit
                }
                /^xcodebuild: error: Timed out waiting for (all )?destinations? matching the provided destination specifier/ {
                    print "Xcode | Generated Release 等待指定模拟器超时"; exit
                }
            ' "$log"
        fi
''' + tail
        # 保留全部静态检查、三个构建、负向探针、Release 扫描和 Generated 一致性测试。
        return section(1, 741) + r'''
    step "枚举 Debug 测试" xcb -configuration Debug -destination "$DEST" test \
        -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
        -test-enumeration-output-path "$LOGS/tests.json"
    if visual_groups_needed; then wallet=1; else wallet=0; fi
    if visual_groups_needed "$ME_VISUAL_PATHS"; then profile=1; else profile=0; fi
    echo "$wallet $profile" >"$LOGS/visual-groups" || exit 1
''' + section(773, 788)

    # 只读本次失败步骤自己的日志，保留原来的日志尾部、汇总和退出码。
    lines[lines.index(tail)] = r'''        if [[ "$1" == test_debug || "$1" == visual_group ]]; then
            python3 -I -B tools/ci/hosted-verify.py failures "$log" || echo "无法提取 XCTest 失败位置"
        fi
''' + tail
    setup = section(1, 698) + section(723, 723) + section(735, 741)
    part = entry["part"]
    if part in VISUAL:
        return setup + "".join(section(i, i) for i in VISUAL[part]) + "summary\n"

    selectors = entry["select"]
    require(part in DEBUG and selectors and all(re.fullmatch(r"\w+(/\w+)?", s) for s in selectors),
            "无效测试组或选择器")
    # 只给第一次 test 添加选择器。崩溃重跑的 test-without-building 必须只选中被中断的用例。
    first = 'xcb "$@" -resultBundlePath "$result" -retry-tests-on-failure'
    require(setup.count(first) == 1, "未找到唯一的 test_debug 首轮命令")
    filters = " ".join("-only-testing:" + s for s in selectors)
    setup = setup.replace(first, first + " " + filters)
    return setup + section(742, 752) + "summary\n"


def executed(nodes, bundle=None):
    for node in nodes:
        kind = node["nodeType"]
        if kind in ("Unit test bundle", "UI test bundle"):
            yield from executed(node["children"], node["name"])
        elif kind == "Test Case":
            require(bundle, "找不到测试所属的目标")
            # 崩溃的首轮也有 Test Case 节点。只有后续重跑确实成功才能补齐这一项。
            if node["result"] in ("Passed", "Expected Failure", "Skipped"):
                yield bundle + "/" + node["nodeIdentifier"]
        else:
            yield from executed(node.get("children", []), bundle)


def check_cases(entry, cases):
    require(len(cases) == entry["count"] and fingerprint(cases) == entry["digest"],
            f"{entry['part']} 的执行清单与枚举不符（预期 {entry['count']}，实际 {len(cases)}）")


def coverage(entry, logs):
    # xcodebuild 退出 0 仍可能漏跑。按用例身份核对，重试同一条不能顶替漏掉的另一条。
    reruns = sorted(logs.glob("test-debug-rerun-*.xcresult"))
    cases = set()
    for result in [logs / "test-debug.xcresult", *reruns]:
        data = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                        "--path", str(result), "--compact"])
        cases.update(executed(json.loads(data)["testNodes"]))
    check_cases(entry, cases)
    print(f"{entry['part']} 已核对 {len(cases)} 个测试，崩溃重跑 {len(reruns)} 轮")
    return len(reruns)


def check(built, tested, matrix, results):
    require(built == tested == "success", f"构建 {built}，测试 {tested}")
    parts = [entry["part"] for entry in matrix["include"]]
    require(len(parts) == len(set(parts)) and set(DEBUG) <= set(parts) <= set(DEBUG) | VISUAL.keys(),
            "分组计划缺失或重复")
    require(("wallet" in parts) == ("withdraw" in parts), "钱包视觉复测缺组")
    require({p for p, value in results.items() if value != ""} == set(parts),
            "分组结果不完整")
    require(all(results[p] in ("0", "1", "2") for p in parts), "重跑次数无效")
    rounds = sum(int(results[p]) for p in parts)
    require(rounds <= 2, "整轮 Debug 测试因 testmanagerd 崩溃重跑超过两轮")
    return f"{len(parts)} 组全部通过，Debug 测试因 testmanagerd 崩溃重跑 {rounds} 轮"


def report_failures(log):
    """按 XCTest 方法归并重试。只展示标识、首次定位和固定分类，不转发断言内容。"""
    name = rb"-\[(\w{1,100}\.\w{1,180} test\w{0,240})\]"
    outcome = re.compile(rb"^Test [Cc]ase '" + name + rb"' (started|failed|passed|skipped)\b")
    source = re.compile(rb"(?:^|/)([\w.+-]{1,128}\.swift:\d{1,8})(?::\d{1,6})?: error: " + name + rb" : ")
    listed = re.compile(rb"[ \t]{1,16}(\w{1,180})\.(test\w{0,240})\(\)[ \t]*\r?\n?")
    locations, failed = {}, {}
    candidates = defaultdict(set)
    in_list = restarted = False
    with log.open("rb") as stream:
        for line in stream:
            # 进程中断时可能没有 Test Case ... failed。Xcode 的清单按错误列出，且省略了目标名。
            if in_list:
                row = listed.fullmatch(line)
                if row:
                    short = b" ".join(row.groups())
                    matches = candidates[short]
                    case = next(iter(matches)) if len(matches) == 1 else short
                    failed.setdefault(case, b"listed")
                    continue
                in_list = False
            if line.rstrip(b"\r\n") == b"Failing tests:":
                in_list = True
                continue
            if line.startswith(b"Restarting after unexpected exit, crash, or test timeout;"):
                restarted = True
            result = outcome.match(line)
            if result:
                case, status = result.groups()
                candidates[case.split(b".", 1)[1]].add(case)
                if status == b"failed" or (status == b"passed" and case in failed):
                    failed[case] = status
            elif b".swift:" in line and b"error: -[" in line:
                site = source.search(line)
                if site:
                    location, case = site.groups()
                    candidates[case.split(b".", 1)[1]].add(case)
                    reason = line[site.end():]
                    kind = "测试错误"
                    if b"Snapshot " in reason and b"does not match reference" in reason:
                        kind = "快照不一致"
                    elif reason.startswith(b"XCTAssert"):
                        kind = "断言失败"
                    locations.setdefault(case, f"{location.decode('ascii')} {kind}")
    note = "。Xcode 报告测试进程重启（意外退出、崩溃或超时）" if restarted else ""
    if not failed:
        print("XCTest | 未识别到用例失败记录" + note)
        return
    print(f"XCTest | 识别到 {len(failed)} 条有过失败记录的用例，最多列出 20 条{note}")
    # 首轮失败后通过的记录排在最后，以免挤掉仍失败的用例。
    for case in sorted(failed, key=lambda c: failed[c] == b"passed")[:20]:
        status = {b"passed": "随后通过", b"failed": "失败", b"listed": "失败清单"}[failed[case]]
        print(f"XCTest | {status} | {case.decode('ascii')} | {locations.get(case, '未找到源码位置')}")


def progress(logs):
    # step 将输出写入文件。仅报告近况，避免在托管日志里转发应用或夹具的原文。
    try:
        latest = max(logs.glob("*.log"), key=lambda p: p.stat().st_mtime_ns)
        info = latest.stat()
        size = info.st_size
        with latest.open("rb") as f:
            f.seek(max(0, size - 131072))
            tail = f.read()
        names = re.findall(rb"^Test [Cc]ase '-\[([\w.]+ \w+)\]' (started|passed|failed)", tail, re.M)
        test = b" ".join(names[-1]).decode() if names else "暂无用例记录"
        print(f"进度  最新日志 {size} 字节  {test}", flush=True)
        return latest, size, info.st_mtime_ns
    except (OSError, ValueError):
        print("进度  正在等待日志", flush=True)


def run(script, logs):
    command = ["/bin/bash", "-c", script, str(VERIFY)]
    last, changed = None, time.monotonic()
    with subprocess.Popen(command, start_new_session=True) as proc:
        while True:
            try:
                code = proc.wait(timeout=HEARTBEAT)
                if code:
                    raise SystemExit(code)
                return
            except subprocess.TimeoutExpired:
                state = progress(logs)
                if state != last:
                    last, changed = state, time.monotonic()
                elif time.monotonic() - changed >= IDLE_LIMIT:
                    # 只结束本次启动的独立进程组，包含 bash 正在等待的 xcodebuild。
                    os.killpg(proc.pid, signal.SIGTERM)
                    try:
                        proc.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        os.killpg(proc.pid, signal.SIGKILL)
                    raise SystemExit("校验日志连续 30 分钟未更新，作业失败")


def output(key, value):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
        print(key + "=" + json.dumps(value, separators=(",", ":")), file=f)


def main(command):
    env = os.environ
    if command == "prepare-runtime":
        prepare_runtime(sys.argv[2])
        return
    if command == "failures":
        try:
            report_failures(Path(sys.argv[2]))
        except OSError:
            sys.exit("XCTest | 读取本步骤的测试日志失败")
        return
    if command == "wait-runtime":
        try:
            wait_for_runtime(sys.argv[2])
        except (KeyError, ValueError, TypeError, OSError, subprocess.SubprocessError) as exc:
            sys.exit(f"无法重试模拟器启动，{exc}")
        return
    if command == "check":
        built, tested = env["BUILT"], env["TESTED"]
        if not env.get("PLAN", "").strip():
            sys.exit(f"构建 {built}，测试 {tested}，未收到测试分组计划")
        print(check(built, tested, json.loads(env["PLAN"]), json.loads(env["RESULTS"])))
        return
    logs = Path(env["COULI_DERIVED_DATA"]) / "verify-logs"
    if command == "build":
        run(program(), logs)
        wallet, profile = (int(v) for v in (logs / "visual-groups").read_text().split())
        matrix = plan(json.loads((logs / "tests.json").read_bytes()), wallet, profile)
        for entry in matrix["include"]:
            print(entry["part"], entry.get("count", "视觉复测"))
        output("plan", matrix)
    elif command == "test":
        entry = json.loads(env["PART"])
        run(program(entry), logs)
        output(entry["part"], coverage(entry, logs) if entry["part"] in DEBUG else 0)
    else:
        raise SystemExit("用法：hosted-verify.py build | test | check | prepare-runtime <runtime> | wait-runtime <UDID> | failures <log>")


if __name__ == "__main__":
    main(sys.argv[1])
