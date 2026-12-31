#!/usr/bin/env python3
"""托管分组的保护用例。仅需 Python 和 bash，运行时不改工程、不调用 Xcode。"""
import collections
import contextlib
import io
import json
import os
import plistlib
import re
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

ci = runpy.run_path(str(Path(__file__).with_name("hosted-verify.py")))
plan, program, check = ci["plan"], ci["program"], ci["check"]
CASES = ["PkgTests/A/testA()", "NewTests/B/testB()"] + [
    f"{target}/A{i}/test{j}()" for target in ("CouliTests", "CouliUITests")
    for i in range(7) for j in range(i + 1)
]


def enumeration(ids=CASES):
    return {"errors": [], "values": [{"disabledTests": [],
            "enabledTests": [{"identifier": s} for s in ids]}]}


class HostedWorkflowConcurrency(unittest.TestCase):
    """同一 PR 只留最新一轮，主干运行不取消，触发范围不缩小。只读工作流文本。"""

    def entries(self):
        """按缩进列出 (键路径, 值)。忽略注释、空白和值外层的引号。"""
        found, stack = [], []
        for raw in Path(".github/workflows/ci.yml").read_text(encoding="utf-8").splitlines():
            line = re.sub(r"(^|\s)#.*", "", raw).rstrip()
            match = re.match(r"""( *)["']?([\w-]+)["']?\s*:(?:\s+(.*))?$""", line)
            if not match:
                continue
            indent = len(match.group(1))
            while stack and stack[-1][0] >= indent:
                stack.pop()
            stack.append((indent, match.group(2)))
            value = re.sub(r"\s+", "", match.group(3) or "").strip("\"'")
            found.append((tuple(key for _, key in stack), value))
        return found

    def test_only_older_runs_of_the_same_pull_request_are_cancelled(self):
        # 作业级并发组也会列入，因此写进 job 或另加一份都不能通过。
        found = [(path, value) for path, value in self.entries() if "concurrency" in path]
        self.assertCountEqual([path for path, _ in found], [
            ("concurrency",),
            ("concurrency", "group"),
            ("concurrency", "cancel-in-progress"),
        ])
        values = dict(found)
        self.assertEqual(values[("concurrency",)], "")
        # github.ref 对每个 PR 固定且互不相同。前缀只能是固定文字或工作流名，不能混入提交号。
        self.assertRegex(values[("concurrency", "group")],
                         r"\A(?:[\w.-]|\$\{\{github\.workflow\}\})+\$\{\{github\.ref\}\}\Z")
        self.assertEqual(values[("concurrency", "cancel-in-progress")],
                         "${{github.event_name=='pull_request'}}")

    def test_pull_requests_and_main_pushes_trigger_without_filters(self):
        found = [(path, value) for path, value in self.entries()
                 if path[0] == "on" and (len(path) == 1 or path[1] in ("pull_request", "push"))]
        # 完整比对，多出 paths、paths-ignore 等任何过滤条件都会失败。
        self.assertCountEqual(found, [
            (("on",), ""),
            (("on", "pull_request"), ""),
            (("on", "push"), ""),
            (("on", "push", "branches"), "[main]"),
        ])


class FakeRuntimeHost:
    """假的托管机。只推进登记、映像和时间，不下载、不调用 simctl 和 sudo。"""
    IMAGE = "/assets/a.asset/AssetData/Restore/runtime.dmg"

    def __init__(self, environment="github-hosted", builds=("23F77",), images=1, delete_after=1, image_after=0, image_first=False,
                 added="Disk Image", ready_after=0, relapse=False, list_errors=0, mounted=True, cache_after=0):
        self.__dict__.update({k: v for k, v in locals().items() if k != "self"})
        self.table, self.calls, self.image = {}, [], False
        self.clock = self.deletes = self.polls = 0
        self.restarted = False
        self.cache = None

    def register(self, kind, build="23F77", state="Ready"):
        uid = f"{len(self.calls):08X}-{len(self.table)}"
        self.table[uid] = dict(identifier=uid, build=build, kind=kind, state=state, path="/assets/a.asset/AssetData")

    def query(self, args, timeout):
        if args[:3] == ["sudo", "-n", "find"]:
            assert args[3:] == ["/assets/a.asset/AssetData", "-name", "*.dmg", "-size", "+100M"], args
            return "".join(f"{self.IMAGE}{n or ''}\n" for n in range(self.images)).encode()
        if args == ["xcrun", "simctl", "list", "runtimes", "-j"]:
            return json.dumps({"runtimes": [ci["RUNTIME"]] if self.mounted else []}).encode()
        if args == ["sw_vers", "-buildVersion"]:
            return b"26B000\n"
        assert args == ["xcrun", "simctl", "runtime", "list", "-j"], args
        if self.restarted:
            self.polls += 1
            if self.polls <= self.list_errors:
                raise subprocess.CalledProcessError(1, args)
            for entry in self.table.values():
                entry["state"] = "Ready" if self.polls > self.ready_after else "Mounting"
        elif self.deletes >= (1 if self.image_first else self.delete_after) and self.image:
            # 登记和映像不一定同时消失，两种先后都可能。
            self.image_after -= 1
            self.image = self.image_after >= 0
        return json.dumps(self.table).encode()

    def run(self, args, check=False, timeout=None):
        code = 0
        if args[:4] == ["sudo", "-n", "test", "-e"]:
            assert args[4] == self.IMAGE
            return subprocess.CompletedProcess(args, 0 if self.image else 1)
        self.calls.append(args)
        if args[0] == "xcodebuild":
            assert args[1:] == ["-downloadPlatform", "iOS", "-buildVersion", "23F77", "-architectureVariant", "arm64"]
            for build in self.builds:
                self.register("Patchable Cryptex Disk Image", build)
            self.image = True
        elif args[:4] == ["sudo", "-n", "cp", "-c"]:
            assert args[4] == self.IMAGE and self.image
            Path(args[5]).touch()
        elif args[:4] == ["xcrun", "simctl", "runtime", "delete"]:
            self.deletes += 1
            code = 30
            if self.deletes >= self.delete_after:
                del self.table[args[4]]
        elif args[:4] == ["xcrun", "simctl", "runtime", "add"]:
            assert not self.image and not any(r["build"] == "23F77" for r in self.table.values()), "重复登记"
            assert Path(args[4]).is_file(), "映像副本已丢失"
            self.register(self.added)
        elif "kickstart" in args:
            self.restarted = True
            if self.relapse:
                self.register("Patchable Cryptex Disk Image")
        elif "dyld_shared_cache" in args:
            assert args == ["xcrun", "simctl", "runtime", "dyld_shared_cache", "update", ci["RUNTIME"]], args
            assert self.restarted and all(r["state"] == "Ready" for r in self.table.values()), "运行时未就绪就生成缓存"
            self.cache = self.clock + self.cache_after
            self.sleep(0)
        else:
            assert args[2] == "chown" or args == ["xcrun", "simctl", "runtime", "scan-and-mount"], args
        if check and code:
            raise subprocess.CalledProcessError(code, args)
        return subprocess.CompletedProcess(args, code)

    def sleep(self, seconds):
        self.clock += seconds
        if self.cache is not None and self.clock >= self.cache:
            folder = self.caches / "26B000" / f"{ci['RUNTIME']}.23F77"
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "dyld_sim_shared_cache_arm64").touch()

    def names(self):
        words = ("-downloadPlatform", "cp", "delete", "add", "kickstart", "dyld_shared_cache")
        return list(dict.fromkeys(w for c in self.calls for w in words if w in c))

    def prepare(self):
        prepare = ci["prepare_runtime"]
        with tempfile.TemporaryDirectory() as folder, \
                patch.object(subprocess, "run", side_effect=self.run), patch("time.sleep", side_effect=self.sleep), \
                patch.object(subprocess, "check_output", side_effect=self.query), \
                patch.dict(os.environ, RUNNER_ENVIRONMENT=self.environment), \
                contextlib.redirect_stdout(io.StringIO()), \
                patch.dict(prepare.__globals__, mounted_bundle=lambda info, name: name in info["runtimes"] or None,
                           DYLD_CACHES=Path(folder)):
            self.caches = Path(folder)
            prepare()


class HostedVerify(unittest.TestCase):
    def test_every_case_once_and_stable_order(self):
        rows = CASES + ["CouliTests/Base"]
        matrix = plan(enumeration(rows), True, True)
        self.assertEqual(matrix, plan(enumeration(reversed(rows)), True, True))
        self.assertEqual(sum("CouliTests/Base" in p.get("select", []) for p in matrix["include"]), 1)
        used = []
        for part in matrix["include"]:
            if "select" in part:
                selected = [c for s in part["select"] for c in CASES if c.startswith(s + "/")]
                ci["check_cases"](part, set(selected))
                used.extend(selected)
        self.assertCountEqual(used, CASES)

    def test_invalid_or_empty_plans_fail(self):
        for invalid in (enumeration([]), enumeration(CASES * 2), enumeration(CASES + ["??"]),
                        dict(enumeration(), errors=["Xcode"])):
            with self.assertRaises(ValueError):
                plan(invalid, False, False)
        with self.assertRaises(ValueError):
            program({"part": "app1", "select": ["A/Bad;exit"]})

    def test_ci_invokes_each_preflight_as_a_separate_command(self):
        workflow = Path(".github/workflows/ci.yml").read_text()
        commands = [line.strip() for line in workflow.splitlines()]
        for script in ("tools/contracts/test_client_vectors.py", "tools/ci/test-hosted-verify.py"):
            self.assertEqual(commands.count(f"python3 -I -B {script}"), 1, script)

    def test_staging_and_debug_check_all_new_release_markers(self):
        build = program()
        for name in ("CLIENT_CLOCK_OFFSET_SEC", "CouliFakeRestoreClick"):
            self.assertEqual(build.count(f"--expect {name} "), 2, name)

    def test_hosted_build_runs_lock_checks_before_splitting_test_jobs(self):
        build = program()
        check = build[build.index("check_lock() {"):].split("\n}", 1)[0]
        for path in ("tools/contracts/sync.sh", "tools/testing/sync-home-goldens.py", "tools/contracts/check_lag.py"):
            self.assertEqual(check.count(f'"$ROOT/{path}"'), 1, path)
        invocation = 'step "快照与 contract.lock 一致（按锁定提交重建核对）" check_lock'
        self.assertEqual(build.count(invocation), 1)
        for entry in plan(enumeration(), True, True)["include"]:
            self.assertNotIn(invocation, program(entry))

    def test_same_count_different_identifiers_fails(self):
        expected = plan(enumeration(), False, False)["include"][0]
        with self.assertRaises(ValueError):
            ci["check_cases"](expected, {"PkgTests/A/testA()", "OtherTests/B/testB()"})

    def test_result_identity_includes_bundle_and_deduplicates_retries(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "A/testA()", "result": "Passed"}
        nodes = [{"nodeType": kind, "name": name, "children": [case, case]}
                 for kind, name in (("Unit test bundle", "Pkg"), ("UI test bundle", "App"))]
        self.assertEqual(set(ci["executed"](nodes)), {"Pkg/A/testA()", "App/A/testA()"})

    def test_interrupted_case_requires_a_completed_retry(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "A/testA()", "result": "Failed"}
        self.assertFalse(list(ci["executed"]([case], "Pkg")))
        self.assertEqual(list(ci["executed"]([case, dict(case, result="Passed")], "Pkg")),
                         ["Pkg/A/testA()"])

    def test_all_original_steps_and_retry_rules(self):
        original = ci["VERIFY"].read_text()
        parts = plan(enumeration(), True, True)["include"]
        build = program()
        scripts = {e["part"]: program(e) for e in parts}
        for script in [build, *scripts.values()]:
            subprocess.run(["/bin/bash", "-n"], input=script, text=True, check=True)
        def steps(script):
            return collections.Counter(re.findall(r"^\s*step (.+)$", script, re.M))
        # 构建 + 一份通用 Debug 入口 + 七项视觉复测，恰好包含原脚本全部步骤。
        visual = "".join(scripts[k] for k in ci["VISUAL"])
        all_steps = steps(build)
        all_steps.update(s for s in steps(scripts["packages"]) if " test_debug " in s)
        all_steps.update(s for s in steps(visual) if " visual_group " in s)
        self.assertEqual(list((steps(original) - all_steps).elements()), [])
        self.assertEqual(sum((all_steps - steps(original)).values()), 1)  # 枚举
        for name in ci["DEBUG"]:
            script = scripts[name]
            self.assertIn("if report_retried_tests; then", script)
            self.assertIn("-retry-tests-on-failure -only-testing:", script)
            self.assertIn('xcb "$@" -resultBundlePath "$result" test-without-building "${only[@]}"',
                          script)

    def test_cancel_missing_result_or_too_many_retries_fails(self):
        for wallet in (True, False):
            for profile in (True, False):
                matrix = plan(enumeration(), wallet, profile)
                results = {e["part"]: "0" for e in matrix["include"]}
                results.update(app1="1", ui4="1")
                check("success", "success", matrix, results)
                for failure in ("cancelled", "failure", "skipped"):
                    with self.assertRaises(ValueError):
                        check("success", failure, matrix, results)
                for value in ("", "-1", "1", "unknown"):
                    with self.assertRaises(ValueError):
                        check("success", "success", matrix, dict(results, packages=value))
                for name in results:
                    with self.assertRaises(ValueError):
                        check("success", "success", matrix, {k: v for k, v in results.items() if k != name})

    def test_missing_plan_reports_job_status_and_still_fails(self):
        for built, tested in (("failure", "skipped"), ("cancelled", "skipped"), ("success", "success")):
            with self.subTest(built=built, tested=tested):
                env = dict(os.environ, BUILT=built, TESTED=tested, PLAN="", RESULTS="{}")
                result = subprocess.run(["python3", "-I", "-B", "tools/ci/hosted-verify.py", "check"],
                                        env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 1)
                self.assertIn(f"构建 {built}，测试 {tested}，未收到测试分组计划", result.stderr)
                self.assertNotIn("Traceback", result.stderr)

    def test_generated_destination_error_survives_long_device_list(self):
        setup = program().split('step "快照与 contract.lock')[0]
        fake = r'''
generated_release_conformance() {
    echo "xcodebuild: error: $REASON: HIDDEN"
    for i in {1..70}; do echo "destination"; done
    return 1
}
step "Generated Release" generated_release_conformance
'''
        cases = [
            ("Unable to find a device matching the provided destination specifier", "找不到指定的模拟器"),
            ("Timed out waiting for all destinations matching the provided destination specifier", "等待指定模拟器超时"),
            ("Other error", None),
        ]
        for reason, expected in cases:
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as dd:
                result = subprocess.run(["/bin/bash", "-c", setup + fake, str(ci["VERIFY"])],
                                        env=dict(os.environ, COULI_DERIVED_DATA=dd, REASON=reason),
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 1)
                self.assertIn("FAIL  Generated Release（退出 1", result.stdout)
                self.assertEqual(result.stdout.splitlines().count("destination"), 60)
                self.assertNotIn("HIDDEN", result.stdout + result.stderr)
                if expected:
                    self.assertIn(f"Xcode | Generated Release {expected}", result.stdout)
                else:
                    self.assertNotIn("Xcode |", result.stdout)

    def test_downloaded_runtime_is_reregistered_as_one_plain_disk_image(self):
        for name, options in {
            "一次删净": {},
            "删除推迟": dict(delete_after=3),
            "登记先消失，映像晚些才清理": dict(image_after=4),
            "映像先消失，登记晚些才清理": dict(image_first=True, delete_after=3),
            "服务重启后暂时查不到，稍后才就绪": dict(list_errors=2, ready_after=5),
            "命令返回后缓存还没写完": dict(cache_after=300),
        }.items():
            with self.subTest(name):
                host = FakeRuntimeHost(**options)
                host.register("Disk Image", build="24B8117")
                host.prepare()
                self.assertEqual(host.names(), ["-downloadPlatform", "cp", "delete", "add", "kickstart", "dyld_shared_cache"])
                self.assertEqual([(r["build"], r["kind"]) for r in host.table.values()],
                                 [("24B8117", "Disk Image"), ("23F77", "Disk Image")])

    def test_plain_disk_image_already_installed_is_kept(self):
        host = FakeRuntimeHost()
        host.register("Disk Image")
        host.prepare()
        self.assertEqual(host.names(), ["kickstart", "dyld_shared_cache"])

    def test_runtime_is_never_touched_outside_hosted_runners(self):
        for environment in ("self-hosted", ""):
            host = FakeRuntimeHost(environment=environment)
            host.register("Patchable Cryptex Disk Image")
            with self.assertRaisesRegex(ValueError, "托管机"):
                host.prepare()
            self.assertEqual(host.calls, [])

    def test_wrong_build_or_unclear_image_stops_before_deleting(self):
        for options in (dict(builds=("23F73",)), dict(builds=()), dict(images=0), dict(images=2)):
            with self.subTest(options):
                host = FakeRuntimeHost(**options)
                with self.assertRaises(ValueError):
                    host.prepare()
                self.assertEqual(host.names(), ["-downloadPlatform"])

    def test_leftover_or_unsettled_registration_fails_within_a_limit(self):
        for options, message in ((dict(delete_after=99), "没有清除原登记"), (dict(image_after=99), "没有清除原登记"),
                                 (dict(relapse=True), "120 秒"), (dict(ready_after=99), "120 秒"),
                                 (dict(added="Patchable Cryptex Disk Image"), "120 秒"),
                                 (dict(mounted=False), "120 秒")):
            with self.subTest(options):
                host = FakeRuntimeHost(**options)
                with self.assertRaisesRegex(ValueError, message):
                    host.prepare()
                self.assertEqual("add" in host.names(), message == "120 秒")
                self.assertLessEqual(host.clock, 420)

    def test_missing_cache_fails_within_a_limit(self):
        host = FakeRuntimeHost(cache_after=9999)
        with self.assertRaisesRegex(ValueError, "公共库缓存"):
            host.prepare()
        self.assertLessEqual(host.clock, 660)

    def test_boot_retries_once_only_if_this_device_shut_down(self):
        # 执行真实的状态栏函数，模拟首次 bootstatus 正常返回后设备却已关机。
        setup = program({"part": "ui1", "select": ["CouliUITests/A"]}).split('step "xcodegen generate"')[0]
        fake = r'''
boots=0
xcrun() {
    case "$1 $2" in
        "simctl list") command xcrun "$@" ;;
        "simctl boot") [[ "$3" == target ]] || exit 77; ((++boots)) ;;
        "simctl bootstatus")
            [[ "$3 $4" == "target -b" ]] || exit 78
            [[ $boots == 1 || -f "$COULI_DERIVED_DATA/ready" ]] || return 145 ;;
        "simctl status_bar")
            [[ "$3 $4 $5 $6" == "target override --time 9:41" ]] || exit 79
            if ((boots <= failures)); then return 149; fi ;;
        *) exit 80 ;;
    esac
}
fix_status_bar "platform=iOS Simulator,id=target"
rc=$?
echo "$boots"
exit "$rc"
'''
        # 托管机上设备仍列为可用，运行时却暂时消失。此时立即再启动会报 401（退出 145）。
        query_script = r'''#!/bin/bash
[[ "$1 $2" == "simctl list" ]] || exit 81
if [[ "$delayed" == 1 && ! -e "$COULI_DERIVED_DATA/seen" ]]; then
    touch "$COULI_DERIVED_DATA/seen"
    echo "$missing"
else
    touch "$COULI_DERIVED_DATA/ready"
    echo "$mounted"
fi
exit "$query"
'''
        for state, query, failures, delayed, boots, code in [
            ("Shutdown", 0, 0, 0, 1, 0), ("Shutdown", 0, 1, 0, 2, 0), ("Shutdown", 0, 2, 0, 2, 149),
            ("Booted", 0, 1, 0, 1, 149), ("Booting", 0, 1, 0, 1, 149), ("Shutdown", 1, 1, 0, 1, 149),
            ("Shutdown", 0, 1, 1, 2, 0),
        ]:
            with self.subTest(state=state, query=query, failures=failures, delayed=delayed), \
                    tempfile.TemporaryDirectory() as dd:
                devices = [{"udid": "target", "state": state, "isAvailable": True},
                           {"udid": "other", "state": "Shutdown", "isAvailable": True}]
                tool = Path(dd) / "xcrun"
                tool.write_text(query_script)
                tool.chmod(0o700)
                bundle = Path(dd) / "iOS.simruntime"
                (bundle / "Contents").mkdir(parents=True)
                (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "iOS"}))
                runtime = {"identifier": "iOS", "isAvailable": True, "bundlePath": str(bundle)}
                info = {"devices": {"iOS": devices}, "runtimes": []}
                env = dict(os.environ, COULI_DERIVED_DATA=dd, PATH=dd + os.pathsep + os.environ["PATH"],
                           missing=json.dumps(info), mounted=json.dumps(dict(info, runtimes=[runtime])),
                           query=str(query), failures=str(failures), delayed=str(delayed))
                result = subprocess.run(["/bin/bash", "-c", setup + fake, str(ci["VERIFY"])],
                                        env=env, text=True, capture_output=True, timeout=20)
                self.assertEqual((result.returncode, result.stdout.strip()), (code, str(boots)), result.stderr)
                self.assertEqual((Path(dd) / "ready").exists(), failures > 0)

    def test_runtime_metadata_must_match_the_device(self):
        with tempfile.TemporaryDirectory() as dd:
            bundle = Path(dd) / "iOS.simruntime"
            runtime = {"identifier": "iOS", "isAvailable": True, "bundlePath": str(bundle)}
            info = {"runtimes": [runtime]}
            self.assertIsNone(ci["mounted_bundle"](info, "iOS"))
            (bundle / "Contents").mkdir(parents=True)
            path = bundle / "Contents/Info.plist"
            for data in (b"<plist>", plistlib.dumps({}), plistlib.dumps({"CFBundleIdentifier": "other"})):
                path.write_bytes(data)
                self.assertIsNone(ci["mounted_bundle"](info, "iOS"))
            path.write_bytes(plistlib.dumps({"CFBundleIdentifier": "iOS"}))
            self.assertEqual(ci["mounted_bundle"](info, "iOS"), bundle)
            runtime["isAvailable"] = False
            self.assertIsNone(ci["mounted_bundle"](info, "iOS"))

    def test_only_stable_runtime_can_retry_and_wait_is_bounded(self):
        device = {"udid": "target", "state": "Shutdown", "isAvailable": True}
        snapshot = json.dumps({"devices": {"iOS": [device]}, "runtimes": []})
        wait = ci["wait_for_runtime"]
        with patch.object(subprocess, "check_output", return_value=snapshot) as query, \
                patch.dict(wait.__globals__, mounted_bundle=lambda *_: next(mounts)), \
                patch("time.sleep") as pause:
            mounts = iter(["old", None, "old", "new", "new"])
            wait("target")
            self.assertEqual(query.call_count, 5)
            mounts = iter(["new"])
            device["state"] = "Booted"
            query.side_effect = [snapshot, json.dumps({"devices": {"iOS": [device]}, "runtimes": []})]
            with self.assertRaisesRegex(ValueError, "关机状态"):
                wait("target")
            query.side_effect = None
            mounts = iter([None] * 40)
            pause.reset_mock()
            with patch("time.monotonic", side_effect=lambda: 3 * pause.call_count):
                with self.assertRaisesRegex(ValueError, "120 秒"):
                    wait("target")
            self.assertEqual(sum(call.args[0] for call in pause.call_args_list), 120)

    def test_idle_process_fails_and_changing_logs_are_distinguishable(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs = Path(tmp)
            log = logs / "test.log"
            log.write_bytes(b"x")
            first = ci["progress"](logs)
            log.write_bytes(b"xx")
            self.assertNotEqual(first, ci["progress"](logs))
            with patch.dict(ci["run"].__globals__, HEARTBEAT=0.05, IDLE_LIMIT=0.1):
                with self.assertRaisesRegex(SystemExit, "日志连续"):
                    ci["run"]("exec sleep 5", logs)

    def test_bash_failure_is_not_hidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(SystemExit) as failure:
                ci["run"]("exit 17", Path(tmp))
            self.assertEqual(failure.exception.code, 17)

    def test_failed_step_keeps_early_locations_and_original_failure(self):
        # 运行原来的 step。断言在末尾 60 行之前，日志含坏字节和不应公开的夹具值。
        fake = r'''
test_debug() {
    printf '\377\000\n'
    echo "/tmp/private path/A.swift:17:3: error: -[CouliTests.Foo testA] : XCTAssertEqual failed - HIDDEN"
    echo "Test Case '-[CouliTests.Foo testA]' failed (0.1 seconds)."
    echo "Test Case '-[CouliTests.Foo testA]' passed (0.1 seconds)."
    echo "/tmp/B.swift:59: error: -[CouliTests.Bar testB] : failed - Snapshot \"HIDDEN\" does not match reference."
    echo "Test Case '-[CouliTests.Bar testB]' failed (0.1 seconds)."
    echo "Test Case '-[CouliTests.Bar testB]' failed (0.1 seconds)."
    echo "Test Case '-[X.X testC]::HIDDEN' failed (1 second)."
    for i in {1..75}; do echo "filler"; done
    return 65
}
step "test Debug" test_debug
'''
        setup = program({"part": "app2", "select": ["CouliTests/A"]}).split('step "xcodegen generate"')[0]
        with tempfile.TemporaryDirectory() as dd:
            result = subprocess.run(["/bin/bash", "-c", setup + fake, str(ci["VERIFY"])],
                                    env=dict(os.environ, COULI_DERIVED_DATA=dd),
                                    capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL  test Debug（退出 65", result.stdout)
        self.assertEqual(result.stdout.count("filler"), 60)
        self.assertIn("CouliTests.Bar testB", result.stdout)
        self.assertEqual(result.stdout.count("B.swift:59"), 1)
        self.assertIn("快照不一致", result.stdout)
        self.assertIn("CouliTests.Foo testA", result.stdout)
        self.assertIn("A.swift:17", result.stdout)
        self.assertIn("随后通过", result.stdout)
        self.assertNotIn("HIDDEN", result.stdout + result.stderr)
        self.assertNotIn("private path", result.stdout + result.stderr)

    def test_failure_report_is_bounded_and_prioritizes_unresolved_cases(self):
        with tempfile.TemporaryDirectory() as dd:
            log = Path(dd) / "test.log"
            lines = [f"Test Case '-[Pkg.C test{i}]' {status} (1 second).\n"
                     for i in range(30) for status in ("failed", "passed")]
            log.write_text("".join(lines) + "Test case '-[Pkg.C testLast]' failed (1 second).\n")
            result = subprocess.run(["python3", "-I", "-B", "tools/ci/hosted-verify.py", "failures", str(log)],
                                    capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0)
        self.assertIn("Pkg.C testLast", result.stdout)
        self.assertEqual(result.stdout.count("Pkg.C test"), 20)
        self.assertIn("31", result.stdout)

    def test_interrupted_case_has_a_location_without_a_failed_event(self):
        # 测试进程退出后，末尾的套件可以全绿。Xcode 仍在失败清单中多次列出同一个方法。
        fake = r'''
test_debug() {
    echo "Test Case '-[CouliUITests.PurchaseTests testPrice]' started (Iteration 1 of 2)."
    echo "/tmp/HIDDEN/Buy.swift:78: error: -[CouliUITests.PurchaseTests testPrice] : XCTAssertTrue failed - HIDDEN"
    echo "/tmp/Other.swift:80: error: -[CouliUITests.PurchaseTests testPrice] : HIDDEN"
    echo "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches."
    echo "Test Suite 'Selected tests' passed"
    printf 'Failing tests:\n\tPurchaseTests.testPrice()\n\tPurchaseTests.testPrice()\n\tPurchaseTests.testPrice()\n'
    echo "** TEST FAILED **"
    for i in {1..75}; do echo "filler"; done
    return 65
}
step "test Debug" test_debug
'''
        setup = program({"part": "ui3", "select": ["CouliUITests/PurchaseTests"]}).split('step "xcodegen generate"')[0]
        with tempfile.TemporaryDirectory() as dd:
            result = subprocess.run(["/bin/bash", "-c", setup + fake, str(ci["VERIFY"])],
                                    env=dict(os.environ, COULI_DERIVED_DATA=dd),
                                    capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 1)
        self.assertIn("FAIL  test Debug（退出 65", result.stdout)
        self.assertEqual(result.stdout.count("filler"), 60)
        self.assertEqual(result.stdout.count("CouliUITests.PurchaseTests testPrice | Buy.swift:78 断言失败"), 1)
        self.assertIn("Xcode 报告测试进程重启", result.stdout)
        self.assertNotIn("HIDDEN", result.stdout + result.stderr)
        self.assertNotIn("Other.swift", result.stdout)

    def test_xcode_list_is_scoped_deduplicated_and_does_not_guess_the_target(self):
        with tempfile.TemporaryDirectory() as dd:
            log = Path(dd) / "test.log"
            log.write_bytes(b"\tOutside.testBefore()\n"
                            b"Test Case '-[A.Shared testX]' started\n"
                            b"/tmp/Private.swift:12: error: -[A.Shared testX] : HIDDEN\n"
                            b"Test Case '-[B.Shared testX]' started\n"
                            b"Test Case '-[A.Known testY]' failed\n"
                            b"Failing tests:\r\n\tKnown.testY()\r\n\tShared.testX()\r\n"
                            b"\tUnknown.testZ()\n\tUnknown.testZ()\n\tBad.testID()::HIDDEN\n"
                            b"** TEST FAILED **\n\tOutside.testAfter()\n"
                            b"Test Case '-[A.Known testY]' passed\n")
            result = subprocess.run(["python3", "-I", "-B", "tools/ci/hosted-verify.py", "failures", str(log)],
                                    capture_output=True, text=True, timeout=10, check=True)
        self.assertIn("识别到 3 条", result.stdout)
        self.assertEqual(result.stdout.count("Unknown testZ | 未找到源码位置"), 1)
        self.assertIn("| Shared testX | 未找到源码位置", result.stdout)
        self.assertIn("随后通过 | A.Known testY", result.stdout.splitlines()[-1])
        self.assertNotRegex(result.stdout + result.stderr, "HIDDEN|Private|Outside|Bad|重启")

    def test_unavailable_diagnostics_preserve_visual_failure(self):
        setup = program({"part": "wallet"}).split('step "xcodegen generate"')[0]
        fake = r'''
python3() { [[ "$3 $4" == "tools/ci/hosted-verify.py failures" ]] && echo "diagnostic"; return 9; }
visual_group() { echo "original"; return 65; }
step "visual" visual_group wallet_visual_tests
'''
        with tempfile.TemporaryDirectory() as dd:
            result = subprocess.run(["/bin/bash", "-c", setup + fake, str(ci["VERIFY"])],
                                    env=dict(os.environ, COULI_DERIVED_DATA=dd),
                                    capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 1)
        self.assertIn("diagnostic", result.stdout)
        self.assertIn("original", result.stdout)
        self.assertIn("FAIL  visual（退出 65", result.stdout)


class HostedVisualGroupSelection(unittest.TestCase):
    """真实运行 program() 里的分组选择。只替换改动清单和 git，不构建，也不读工作区状态。"""
    WALLET = "Packages/Features/Sources/Wallet/A.swift"
    PROFILE = "Packages/Features/Sources/Me/A.swift"
    SHARED = "Packages/DesignSystem/Sources/A.swift"
    # 只有路径开头才算命中。
    UNRELATED = "docs/Packages/Features/Sources/Wallet/A.swift docs/Packages/Features/Sources/Me/A.swift"
    # 每行 76 字节，共约 1.5 MB，远超管道缓冲。由 bash 内建命令生成，不经过 argv。
    BULK = r"printf 'docs/filler/%060d.md\n' {1..20000}"

    @staticmethod
    def cut(script, start, end):
        # 任一锚点缺失都直接报错，避免误跑后面的真实步骤。
        begin = script.index(start)
        return script[begin:script.index(end, begin)]

    def selected(self, listing, force="0"):
        """listing 是 changed_paths 的函数体。传 None 时保留原函数，由假 git 报错。"""
        script = program()
        options = re.search(r"^set -.*$", script, re.M).group()
        functions = self.cut(script, "readonly VISUAL_GROUP_PATHS=", "readonly NO_RETRY_TEST_PATTERN=")
        marker = '-test-enumeration-output-path "$LOGS/tests.json"\n'
        choose = self.cut(script, marker, 'step "release-scan --self-test Debug 包"')[len(marker):]
        fake = "git() { return 128; }\n"
        if listing is not None:
            fake += "changed_paths() {\n" + listing + "\n}\n"
        with tempfile.TemporaryDirectory() as dd:
            result = subprocess.run(["/bin/bash", "-c", "\n".join((options, functions, fake, choose))],
                                    env={"PATH": os.environ["PATH"], "LOGS": dd, "VERIFY_ALL_VISUAL": force},
                                    cwd=dd, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            wallet, profile = (int(v) for v in (Path(dd) / "visual-groups").read_text().split())
        matrix = plan(enumeration(), wallet, profile)
        return [e["part"] for e in matrix["include"] if e["part"] not in ci["DEBUG"]]

    def early(self, paths):
        return rf"printf '%s\n' {paths}; {self.BULK}"

    def late(self, paths):
        return rf"{self.BULK}; printf '%s\n' {paths}"

    def test_large_change_list_selects_exactly_the_affected_groups(self):
        both = f"{self.WALLET} {self.PROFILE}"
        for name, listing, expected in (
            ("两边均命中", self.early(both), ["wallet", "withdraw", "profile"]),
            ("共用组件命中两边", self.early(self.SHARED), ["wallet", "withdraw", "profile"]),
            ("仅钱包", self.early(self.WALLET), ["wallet", "withdraw"]),
            ("仅我的", self.early(self.PROFILE), ["profile"]),
            ("都不影响", self.early(self.UNRELATED), []),
            ("命中在清单末尾", self.late(both), ["wallet", "withdraw", "profile"]),
        ):
            with self.subTest(name):
                self.assertEqual(self.selected(listing), expected)

    def test_small_change_list_selects_exactly_the_affected_groups(self):
        for name, paths, expected in (
            ("仅钱包", self.WALLET, ["wallet", "withdraw"]),
            ("仅我的", self.PROFILE, ["profile"]),
            ("都不影响", self.UNRELATED, []),
        ):
            with self.subTest(name):
                self.assertEqual(self.selected(rf"printf '%s\n' {paths}"), expected)

    def test_forced_or_unknown_range_still_runs_every_group(self):
        for name, listing, force in (
            ("强制全跑", self.early(self.UNRELATED), "1"),
            ("算不出改动范围", None, "0"),
            ("没有改动", ":", "0"),
        ):
            with self.subTest(name):
                self.assertEqual(self.selected(listing, force), ["wallet", "withdraw", "profile"])


if __name__ == "__main__":
    unittest.main()
