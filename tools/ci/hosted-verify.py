#!/usr/bin/env python3
"""在托管机上分开执行 verify.sh 的构建、全套 Debug 测试和按需的视觉复测。

测试包只在构建机上从头编一次，各测试组核对无误后直接执行。核对不上就照旧自行编译。
"""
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
# 视觉复测按完整变更清单筛选。已核对各段行号和检查步骤。
VERIFY_SHA256 = "952813ee408311237da5bfa8da999509b4dd63d6ddbfdfd14d4f10b37cffd59a"
APP = ("app1", "app2")
UI = ("ui1", "ui2", "ui3", "ui4")
DEBUG = ("packages", *APP, *UI)
VISUAL = {"wallet": (758, 759, 761), "withdraw": (760,), "profile": (767, 768, 769)}
# Apple 同时提供 23F73 和 23F77 两个 iOS 26.5。只写 26.5 会随机下到其中一个，这里固定为本机验收用的版本。
RUNTIME, RUNTIME_BUILD = "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "23F77"
DYLD_CACHES = Path("/Library/Developer/CoreSimulator/Caches/dyld")
# 相对 DerivedData。测试组只需要这一个目录就能执行，不需要中间文件。
TEST_PRODUCTS = Path("Build/Products/Debug-iphonesimulator")
# 测试包与这几项绑定。构建机和测试机有任何一项不同，测试机就自行编译。
FACTS = ("commit", "xcode", "device", "root", "dd")
# 只带文件、权限位和符号链接。扩展属性等附加信息不带，结果不随机器而变。
TAR = ("/usr/bin/tar", "--no-mac-metadata", "--no-xattrs", "--no-acls", "--no-fflags")
# 正常只要几十秒。这是可选的提速步骤，卡住就放弃，少占作业的时限。
TAR_LIMIT = 5 * 60
# 打包、下载、核对、解包出问题都不算检查失败，照旧自行编译。
UNUSABLE = (KeyError, ValueError, OSError, subprocess.SubprocessError)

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


def registrations():
    data = subprocess.check_output(["xcrun", "simctl", "runtime", "list", "-j"], timeout=60)
    return [r for r in json.loads(data).values() if r.get("build") == RUNTIME_BUILD]


def runtime_settled():
    entries = registrations()
    if [(r["kind"], r["state"]) for r in entries] != [("Disk Image", "Ready")]:
        return False
    info = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"], timeout=60))
    return mounted_bundle(info, RUNTIME) is not None


def prepare_runtime():
    """下载 iOS 26.5，改登记为普通磁盘映像。

    下载得到的运行时按 cryptex 登记，系统可能中途重新挂载，正在运行的模拟器随之关机（Apple 191574717）。
    做法同 GitHub 对预装运行时的修复 actions/runner-images#15416，普通磁盘映像不会被重新挂载。
    """
    # 会删除已有登记，绝不能在开发者自己的电脑上执行。
    require(os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted", "只能在 GitHub 托管机上重新登记运行时")
    if not registrations():
        subprocess.run(["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", RUNTIME_BUILD,
                        "-architectureVariant", "arm64"], check=True, timeout=30 * 60)
    entries = registrations()
    require(entries, f"下载后没有找到 iOS 26.5 ({RUNTIME_BUILD})")
    if any(r["kind"] != "Disk Image" for r in entries):
        register_as_disk_image(entries)
    # 与重启机器等效，让系统立刻按新登记挂载。重复登记在这里就会暴露，不会拖到测试中途。
    subprocess.run(["sudo", "-n", "launchctl", "kickstart", "-k",
                    "system/com.apple.CoreSimulator.simdiskimaged"], check=True)
    for _ in range(12):
        time.sleep(10)
        try:
            if runtime_settled():
                print(f"iOS 26.5 ({RUNTIME_BUILD}) 已登记为普通磁盘映像", flush=True)
                break
        except (subprocess.SubprocessError, json.JSONDecodeError) as exc:
            print(f"服务重启后暂时查不到运行时，{exc}", flush=True)
    else:
        raise ValueError("120 秒内未确认 iOS 26.5 只有一条就绪的普通磁盘映像登记")
    build_dyld_cache()


def build_dyld_cache():
    """先生成模拟器的公共库缓存，再启动设备。

    没有缓存时，每个新进程都要逐个加载系统库，网页和辅助功能会慢到超时。GitHub 只给镜像预装的运行时生成过。
    """
    system = subprocess.check_output(["sw_vers", "-buildVersion"], timeout=60).decode().strip()
    cache = DYLD_CACHES / system / f"{RUNTIME}.{RUNTIME_BUILD}" / "dyld_sim_shared_cache_arm64"
    before, start = cache.is_file(), time.monotonic()
    subprocess.run(["xcrun", "simctl", "runtime", "dyld_shared_cache", "update", RUNTIME], check=True, timeout=10 * 60)
    # 命令只负责排队，返回时缓存可能还没写完。写完后系统才把它移到这个路径。
    for _ in range(60):
        if cache.is_file():
            print(f"公共库缓存原来{'已有' if before else '没有'}，现已就绪，等待 {time.monotonic() - start:.0f} 秒", flush=True)
            return
        time.sleep(10)
    raise ValueError("10 分钟内没有生成 iOS 26.5 的公共库缓存")


def register_as_disk_image(entries):
    found = subprocess.check_output(["sudo", "-n", "find", *sorted({r["path"] for r in entries}),
                                     "-name", "*.dmg", "-size", "+100M"], timeout=60)
    images = found.decode().splitlines()
    require(len(images) == 1, f"运行时应有一个映像文件，实际 {len(images)} 个")
    with tempfile.TemporaryDirectory() as directory:
        # 删除登记会连映像一起删掉，先留一份。同一磁盘上是即时克隆，不多占空间。
        copy = str(Path(directory) / f"{RUNTIME_BUILD}.dmg")
        subprocess.run(["sudo", "-n", "cp", "-c", images[0], copy], check=True)
        subprocess.run(["sudo", "-n", "chown", str(os.getuid()), copy], check=True)
        remove_registrations(images[0])
        # 默认会校验 Apple 签名，并等到挂载完成。
        subprocess.run(["xcrun", "simctl", "runtime", "add", copy], check=True, timeout=10 * 60)


def remove_registrations(image):
    # 映像还在时系统会再次登记它，随后的 add 就会因重复而失败。删除可能推迟，也可能只删登记、留下映像（退出 30），
    # 所以不看 delete 的退出码，反复核对到登记和映像都消失。
    for attempt in range(31):
        if attempt:
            time.sleep(10)
        entries = registrations()
        left = subprocess.run(["sudo", "-n", "test", "-e", image]).returncode == 0
        if not entries and not left:
            return
        for entry in entries:
            subprocess.run(["xcrun", "simctl", "runtime", "delete", entry["identifier"]])
        if not entries and attempt % 3 == 2:
            subprocess.run(["xcrun", "simctl", "runtime", "scan-and-mount"])
    raise ValueError(f"5 分钟内没有清除原登记，剩余 {len(entries)} 条，映像{'仍在' if left else '已删除'}")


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


def build_facts(dd):
    """本机编译环境各项的指纹。取不到或有疑问就抛错，不猜。"""
    def query(*args):
        # 命令自己的报错不进公开日志，失败原因由调用方按类别给出。
        return subprocess.check_output(list(args), timeout=60, stderr=subprocess.DEVNULL).decode()

    # 断言里的源码位置、快照基准和夹具按检出目录的绝对路径读取，所以提交和两处路径都要相同。
    require(not query("git", "status", "--porcelain", "--untracked-files=no").strip(), "工作区有未提交的改动")
    commit = query("git", "rev-parse", "HEAD").strip()
    xcode = " ".join(query("xcodebuild", "-version").split())
    # 按具体模拟器构建时，资源会按设备类型裁剪。
    target = re.fullmatch(r"platform=iOS Simulator,id=([0-9A-Fa-f-]+)", os.environ.get("COULI_SIM_DESTINATION", ""))
    require(target, "没有按编号指定模拟器")
    listing = query("xcrun", "simctl", "list", "devices", "-j")
    try:
        found = [(device["deviceTypeIdentifier"], runtime)
                 for runtime, group in json.loads(listing)["devices"].items()
                 for device in group if device["udid"] == target.group(1)]
    except (ValueError, TypeError, LookupError, AttributeError):
        found = []
    require(len(found) == 1 and all(isinstance(text, str) for text in found[0]), "无法唯一确认目标模拟器")
    values = (commit, xcode, " ".join(found[0]), os.getcwd(), os.path.abspath(dd))
    # 这份说明会经作业输出和步骤环境显示在公开日志里，所以只交出各项的指纹，不交命令输出的原文。
    return {name: hashlib.sha256(value.encode()).hexdigest() for name, value in zip(FACTS, values)}


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def pack(dd, archive, facts):
    """构建机把测试包打成一个文件。摘要和 facts 经作业输出交给测试机，不随文件走。"""
    products, archive = Path(dd) / TEST_PRODUCTS, Path(archive)
    try:
        require(products.is_dir() and not products.is_symlink(), "没有找到测试包目录")
        archive.parent.mkdir(parents=True, exist_ok=True)
        # 上传会丢掉可执行位和符号链接，所以先打成 tar。
        subprocess.run([*TAR, "-czf", str(archive), "-C", str(products.parent), products.name], check=True,
                       timeout=TAR_LIMIT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return dict(facts, sha256=sha256_of(archive))
    except BaseException:
        # 失败时不留文件，后面的上传步骤也就无物可传。
        try:
            archive.unlink()
        except OSError:
            pass
        raise


def restore(expected, facts, archive, dd):
    """全部核对通过才解包。不能用时一律抛 ValueError，并且不留下解了一半的目录。"""
    try:
        expected = json.loads(expected)
    except ValueError:
        expected = None
    require(isinstance(expected, dict) and isinstance(expected.get("sha256"), str)
            and re.fullmatch(r"[0-9a-f]{64}", expected["sha256"]), "构建机没有给出测试包")
    built = {key: value for key, value in expected.items() if key != "sha256"}
    require(built == facts, "编译环境不同：" + "、".join(
        [key for key in FACTS if built.get(key) != facts.get(key)] or ["项目不同"]))
    archive, dd = Path(archive), Path(dd)
    target = dd / TEST_PRODUCTS
    try:
        require(archive.is_file(), "没有取到测试包")
        require(sha256_of(archive) == expected["sha256"], "测试包摘要不符")
        require(not os.path.lexists(target), "测试包目录已存在")
        dd.mkdir(parents=True, exist_ok=True)
        # 先解到临时目录，完整无误再改名就位。出错时临时目录连同解出的内容一起删掉。
        with tempfile.TemporaryDirectory(dir=dd) as staging:
            subprocess.run([*TAR, "-xpzf", str(archive), "-C", staging], check=True,
                           timeout=TAR_LIMIT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            unpacked = Path(staging) / target.name
            require(os.listdir(staging) == [target.name] and unpacked.is_dir() and not unpacked.is_symlink(),
                    "测试包里不是产物目录")
            target.parent.mkdir(parents=True, exist_ok=True)
            unpacked.rename(target)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"测试包解不开（{reason(exc)}）") from None


def reason(exc):
    # 只转述本脚本自己写的原因。命令失败只报命令名和退出码，其他异常只报类别，都不带输出和路径。
    if type(exc) is ValueError:
        return str(exc)
    if isinstance(exc, (subprocess.CalledProcessError, subprocess.TimeoutExpired)):
        command = exc.cmd if isinstance(exc.cmd, (list, tuple)) else [exc.cmd]
        name = os.path.basename(str(command[0])) if command else "命令"
        return f"{name} 超时" if isinstance(exc, subprocess.TimeoutExpired) else f"{name} 退出 {exc.returncode}"
    return type(exc).__name__


def restored(env, dd):
    """确认是本轮构建机按同一提交、同一环境编出的测试包才用。返回是否已就位。"""
    start = time.monotonic()
    try:
        require(env.get("PRODUCTS", "").strip(), "构建机没有给出测试包")
        restore(env["PRODUCTS"], build_facts(dd), env["PRODUCTS_ARCHIVE"], dd)
    except UNUSABLE as exc:
        print(f"::notice title=编译产物::没有使用构建机的编译产物，本组自行编译（{reason(exc)}）", flush=True)
        return False
    finally:
        # 用完或用不上都删掉下载的文件，把磁盘留给后面的编译和测试。删不掉不影响结论。
        try:
            os.unlink(env["PRODUCTS_ARCHIVE"])
        except (KeyError, OSError):
            pass
    print(f"已取用构建机的编译产物，核对并解包 {time.monotonic() - start:.0f} 秒，本组不再编译", flush=True)
    return True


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


def program(entry=None, prebuilt=False):
    """读取原脚本，不写回。每个作业都在独立检出上生成工程，使用同样的模拟器设置。

    prebuilt 表示测试包已核对并就位，首轮直接执行。
    """
    raw = VERIFY.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == VERIFY_SHA256, "verify.sh 已变更，须重新核对分段")
    lines = raw.decode().splitlines(keepends=True)
    lines[lines.index("fix_status_bar() {\n")] = HOSTED_BOOT

    def section(first, last):
        return "".join(lines[first - 1:last])

    tail = '        tail -n 60 "$log"\n'
    if entry is None:
        require(not prebuilt, "构建脚本不使用已编好的测试包")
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
        # 前面的构建和探针用过同一个构建目录。清空后，枚举这一步从头编出的测试包才交给各测试组。
        return section(1, 742) + r'''
    step "清空构建目录（测试用的包从头编译）" rm -rf "$DD/Build"
    step "枚举 Debug 测试" xcb -configuration Debug -destination "$DEST" test \
        -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
        -test-enumeration-output-path "$LOGS/tests.json"
    if visual_groups_needed; then wallet=1; else wallet=0; fi
    if visual_groups_needed "$ME_VISUAL_PATHS"; then profile=1; else profile=0; fi
    echo "$wallet $profile" >"$LOGS/visual-groups" || exit 1
''' + section(774, 789)

    # 只读本次失败步骤自己的日志，保留原来的日志尾部、汇总和退出码。
    lines[lines.index(tail)] = r'''        if [[ "$1" == test_debug || "$1" == visual_group ]]; then
            python3 -I -B tools/ci/hosted-verify.py failures "$log" || echo "无法提取 XCTest 失败位置"
        fi
''' + tail
    setup = section(1, 698) + section(724, 724) + section(736, 742)
    part = entry["part"]
    if part in VISUAL:
        require(not prebuilt, "视觉复测不使用已编好的测试包")
        return setup + "".join(section(i, i) for i in VISUAL[part]) + "summary\n"

    selectors = entry["select"]
    require(part in DEBUG and selectors and all(re.fullmatch(r"\w+(/\w+)?", s) for s in selectors),
            "无效测试组或选择器")
    # 只给第一次 test 添加选择器。崩溃重跑的 test-without-building 必须只选中被中断的用例。
    first = 'xcb "$@" -resultBundlePath "$result" -retry-tests-on-failure'
    require(setup.count(first) == 1, "未找到唯一的 test_debug 首轮命令")
    filters = " ".join("-only-testing:" + s for s in selectors)
    setup = setup.replace(first, first + " " + filters)
    if prebuilt:
        # 只换首轮的动作。选择器、失败重试、金额用例不重试和崩溃重跑都不变。
        action = "-test-iterations 2 test || code=$?"
        require(setup.count(action) == 1, "未找到唯一的 test_debug 首轮动作")
        setup = setup.replace(action, "-test-iterations 2 test-without-building || code=$?")
    return setup + section(743, 753) + "summary\n"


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
        try:
            prepare_runtime()
        except (KeyError, ValueError, OSError, subprocess.SubprocessError) as exc:
            sys.exit(f"无法准备 iOS 26.5 模拟器，{exc}")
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
    dd = Path(env["COULI_DERIVED_DATA"])
    logs = dd / "verify-logs"
    if command == "build":
        run(program(), logs)
        wallet, profile = (int(v) for v in (logs / "visual-groups").read_text().split())
        matrix = plan(json.loads((logs / "tests.json").read_bytes()), wallet, profile)
        for entry in matrix["include"]:
            print(entry["part"], entry.get("count", "视觉复测"))
        output("plan", matrix)
        # 到这里构建和枚举都已通过。打包只是提速用的旁路，失败不改变本作业的结论。
        try:
            start = time.monotonic()
            archive = Path(env["PRODUCTS_ARCHIVE"])
            products = pack(dd, archive, build_facts(dd))
            print(f"编译产物已打包，{archive.stat().st_size / 1048576:.0f} MB，打包 {time.monotonic() - start:.0f} 秒",
                  flush=True)
            output("products", products)
        except UNUSABLE as exc:
            print(f"::notice title=编译产物::没有打包编译产物，各测试组自行编译（{reason(exc)}）", flush=True)
    elif command == "test":
        entry = json.loads(env["PART"])
        # 视觉复测三组照旧自行编译。用上测试包之后再出错就是失败，不回头编译重跑。
        run(program(entry, entry["part"] in DEBUG and restored(env, dd)), logs)
        output(entry["part"], coverage(entry, logs) if entry["part"] in DEBUG else 0)
    else:
        raise SystemExit("用法：hosted-verify.py build | test | check | prepare-runtime | wait-runtime <UDID> | failures <log>")


if __name__ == "__main__":
    main(sys.argv[1])
