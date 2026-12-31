#!/usr/bin/env python3
"""托管分组的保护用例。仅需 Python 和 bash，运行时不改工程、不调用 Xcode。"""
import collections
import contextlib
import gzip
import hashlib
import io
import json
import os
import plistlib
import re
import runpy
import shutil
import subprocess
import tarfile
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
        clear = 'step "清空构建目录（测试用的包从头编译）" rm -rf "$DD/Build"'
        enumerate_tests = 'step "枚举 Debug 测试" xcb -configuration Debug -destination "$DEST" test \\'
        self.assertEqual(all_steps - steps(original), steps(clear + "\n" + enumerate_tests))
        self.assertRegex(build, rf"(?m)^ *{re.escape(clear)}\n *{re.escape(enumerate_tests)}$")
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


PRODUCTS_DIR = Path("Build/Products/Debug-iphonesimulator")  # 接口约定的位置，不从实现里取。
FAILURES = (KeyError, ValueError, OSError, subprocess.SubprocessError)


def make_products(dd):
    """仿一份测试包：可执行文件、框架里的符号链接、嵌套和空目录、中文文件名，以及压不小的内容。"""
    root = Path(dd) / PRODUCTS_DIR
    framework = root / "Couli.app/Frameworks/Kit.framework"
    (framework / "Versions/A").mkdir(parents=True)
    (framework / "Versions/A/Kit").write_bytes(b"\xcf\xfa\xed\xfe kit")
    (framework / "Versions/Current").symlink_to("A")
    (framework / "Kit").symlink_to("Versions/Current/Kit")
    (root / "Couli.app/Couli").write_bytes(bytes(range(256)))
    (root / "Couli.app/Couli").chmod(0o755)
    (root / "Couli.app/Info.plist").write_bytes(b"plist")
    (root / "Couli.app/Info.plist").chmod(0o644)
    (root / "Couli.app/空 目录").mkdir()
    (root / "钱包_测试.bundle").mkdir()
    (root / "钱包_测试.bundle/说明 文件.txt").write_text("两分钱", encoding="utf-8")
    for i in range(6):
        noise = b"".join(hashlib.sha256(b"%d-%d" % (i, n)).digest() for n in range(4096))
        (root / f"noise{i}.o").write_bytes(noise)
    return root


def snapshot(root):
    found = {}
    for path in sorted(Path(root).rglob("*")):
        if path.is_symlink():
            state = ("link", os.readlink(path))
        elif path.is_dir():
            state = ("dir",)
        else:
            state = ("file", bool(path.stat().st_mode & 0o111), hashlib.sha256(path.read_bytes()).hexdigest())
        found[str(path.relative_to(root))] = state
    return found


def mark(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class FakeBuildHost:
    """假的构建机或测试机。只替身取数命令，打包和还原用真的文件与 tar。"""
    UDID = "AAAAAAAA-0000-0000-0000-000000000001"
    PHONE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
    IOS = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
    COMMIT = "5240b8a0" * 5
    REAL = staticmethod(subprocess.check_output)

    def __init__(self, folder, dd="DerivedData", **changes):
        self.folder = Path(folder)
        self.dd = self.folder / dd
        self.logs = self.dd / "verify-logs"
        self.products = self.dd / PRODUCTS_DIR
        self.archive = self.folder / "debug-products/debug-products.tar.gz"
        self.status, self.commit = b"", self.COMMIT
        self.xcode = "Xcode 27.2\nBuild version 27B100\n"
        self.phone, self.runtime, self.cwd = self.PHONE, self.IOS, os.getcwd()
        self.broken, self.nodes = {}, []
        self.env = {"COULI_DERIVED_DATA": str(self.dd), "PRODUCTS_ARCHIVE": str(self.archive),
                    "COULI_SIM_DESTINATION": f"platform=iOS Simulator,id={self.UDID}"}
        self.__dict__.update(changes)
        # 同名前缀的设备、同类型不同系统的设备都不能被当成目标。
        self.devices = {self.runtime: [{"udid": self.UDID + "0", "deviceTypeIdentifier": "other"},
                                       {"udid": self.UDID, "deviceTypeIdentifier": self.phone}],
                        "other-runtime": [{"udid": "B", "deviceTypeIdentifier": self.phone}], "empty": []}

    def query(self, args, **options):
        if args[:3] == ["xcrun", "xcresulttool", "get"]:
            return json.dumps({"testNodes": self.nodes}).encode()
        known = {("git", "status", "--porcelain", "--untracked-files=no"): self.status,
                 ("git", "rev-parse", "HEAD"): self.commit.encode() + b"\n",
                 ("xcodebuild", "-version"): self.xcode.encode(),
                 ("xcrun", "simctl", "list", "devices", "-j"): json.dumps({"devices": self.devices}).encode()}
        if tuple(args) not in known:
            assert args[0] not in ("git", "xcodebuild", "xcrun"), args
            return self.REAL(args, **options)
        # 标准错误不进日志。漏掉任何一条命令都会在这里报错。
        assert options == {"timeout": 60, "stderr": subprocess.DEVNULL}, (args, options)
        if args[0] in self.broken:
            raise self.broken[args[0]]
        return known[tuple(args)]

    @contextlib.contextmanager
    def active(self, **env):
        with patch.dict(os.environ), patch.object(subprocess, "check_output", side_effect=self.query), \
                patch("os.getcwd", return_value=self.cwd):
            # 托管机上跑本文件时，这些变量本来就有真值，先清掉。
            for key in ("COULI_DERIVED_DATA", "COULI_SIM_DESTINATION", "PRODUCTS_ARCHIVE", "PRODUCTS", "PART",
                        "GITHUB_OUTPUT"):
                os.environ.pop(key, None)
            os.environ.update(self.env, **env)
            yield

    def facts(self):
        with self.active():
            return ci["build_facts"](self.dd)

    def main(self, command, run, **env):
        """返回（写出的输出，打印的行）。run 代替真正执行脚本，其余都走真实代码。"""
        out = self.folder / "github-output"
        out.write_text("")
        text = io.StringIO()
        try:
            with self.active(GITHUB_OUTPUT=str(out), **env), contextlib.redirect_stdout(text), \
                    patch.dict(ci["main"].__globals__, run=run):
                ci["main"](command)
        finally:
            self.outputs = dict(line.split("=", 1) for line in out.read_text().splitlines())
            self.printed = text.getvalue().splitlines()
            self.notices = [line for line in self.printed if line.startswith("::notice")]
        return self.outputs


class PrebuiltFacts(unittest.TestCase):
    """两台机器各自报告的身份。少一项或认错设备，就可能测到别的代码。"""

    def test_facts_identify_commit_xcode_device_and_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            host = FakeBuildHost(folder)
            # 说明会显示在公开日志里，每一项只给原文的 SHA-256。
            expected = {"commit": mark(host.COMMIT), "xcode": mark("Xcode 27.2 Build version 27B100"),
                        "device": mark(f"{host.PHONE} {host.IOS}"), "root": mark(os.getcwd()), "dd": mark(str(host.dd))}
            self.assertEqual(host.facts(), expected)
            host.status = b"\n"
            # 空白多少不算环境不同。
            host.commit, host.xcode = f" {host.COMMIT} \n", "\nXcode  27.2\r\n\tBuild version 27B100"
            with host.active():
                self.assertEqual(ci["build_facts"](str(host.dd)), expected)
                self.assertEqual(ci["build_facts"](Path("DerivedData"))["dd"], mark(os.path.abspath("DerivedData")))
            chinese = FakeBuildHost(folder, dd="构建 目录", cwd="/工作/凑狸")
            self.assertEqual(chinese.facts(), dict(expected, root=mark("/工作/凑狸"), dd=mark(f"{folder}/构建 目录")))

    def test_one_changed_value_changes_only_its_own_fact(self):
        with tempfile.TemporaryDirectory() as folder:
            base = FakeBuildHost(folder).facts()
            self.assertEqual(FakeBuildHost(folder).facts(), base)
            for key, changes in (("commit", dict(commit=FakeBuildHost.COMMIT[:-1] + "1")),
                                 ("xcode", dict(xcode="Xcode 27.2\nBuild version 27B101\n")),
                                 ("device", dict(phone=FakeBuildHost.PHONE + "-Pro")),
                                 ("device", dict(runtime=FakeBuildHost.IOS[:-1] + "4")),
                                 ("root", dict(cwd=os.getcwd() + "2")), ("dd", dict(dd="DerivedData2"))):
                with self.subTest(changes):
                    changed = FakeBuildHost(folder, **changes).facts()
                    self.assertEqual({k for k in base.keys() | changed.keys() if base.get(k) != changed.get(k)}, {key})

    def test_modified_sources_or_unclear_device_have_no_facts(self):
        def dirty(host): host.status = b" M App/Sources/A.swift\n"
        def no_destination(host): del host.env["COULI_SIM_DESTINATION"]
        def by_name(host): host.env["COULI_SIM_DESTINATION"] = "platform=iOS Simulator,name=iPhone 17"
        def missing(host): host.devices = {host.IOS: [{"udid": "B", "deviceTypeIdentifier": host.PHONE}]}
        def duplicate(host): host.devices["other-runtime"].append(host.devices[host.IOS][1])
        for change, message in ((dirty, "工作区有未提交的改动"), (no_destination, "没有按编号指定模拟器"),
                                (by_name, "没有按编号指定模拟器"), (missing, "无法唯一确认目标模拟器"),
                                (duplicate, "无法唯一确认目标模拟器")):
            with self.subTest(change.__name__), tempfile.TemporaryDirectory() as folder:
                host = FakeBuildHost(folder)
                change(host)
                with self.assertRaisesRegex(ValueError, f"^{message}$"):
                    host.facts()


class PrebuiltArchive(unittest.TestCase):
    """真实打包和还原。核对不上就不能解包，失败也不留半份产物。"""
    FACTS = {"commit": "c" * 40, "xcode": "Xcode 27.2 Build version 27B100", "device": "iPhone-17 iOS-26-5",
             "root": "/work/ios", "dd": "/temp/DerivedData"}

    @contextlib.contextmanager
    def packed(self):
        with tempfile.TemporaryDirectory() as folder:
            source, target = Path(folder) / "build", Path(folder) / "test"
            target.mkdir()
            products = make_products(source)
            archive = Path(folder) / "new/nested/debug-products.tar.gz"
            yield ci["pack"](source, archive, dict(self.FACTS)), archive, target, snapshot(products)

    def rejected(self, expected, archive, dd, facts=None):
        with self.assertRaises(ValueError):
            ci["restore"](expected, dict(self.FACTS) if facts is None else facts, archive, dd)
        self.assertFalse(os.path.lexists(dd / PRODUCTS_DIR))
        self.assertEqual([p for p in dd.rglob("*") if p.is_symlink() or not p.is_dir()], [], "留下了解出的文件")

    def test_products_location_is_the_debug_simulator_folder(self):
        self.assertEqual(ci["TEST_PRODUCTS"], PRODUCTS_DIR)

    def test_round_trip_keeps_every_file_mode_link_and_name(self):
        # 托管机可能没有设置语言，中文文件名在两种环境下都要原样还原。
        for language in ("C", "en_US.UTF-8"):
            with self.subTest(language), patch.dict(os.environ, LC_ALL=language, LANG=language), \
                    self.packed() as (packed, archive, target, before):
                self.assertEqual(packed, dict(self.FACTS, sha256=digest(archive)))
                self.assertEqual(archive.read_bytes()[:2], b"\x1f\x8b")
                with tarfile.open(archive, "r:gz") as tar:
                    self.assertEqual({name.split("/")[0] for name in tar.getnames()}, {PRODUCTS_DIR.name})
                self.assertIsNone(ci["restore"](json.dumps(packed), dict(self.FACTS), archive, target))
                self.assertEqual(snapshot(target / PRODUCTS_DIR), before)
                self.assertFalse((target / PRODUCTS_DIR).is_symlink())

    def test_failed_pack_leaves_no_archive(self):
        with tempfile.TemporaryDirectory() as folder:
            archive = Path(folder) / "out/debug-products.tar.gz"
            with self.assertRaises(ValueError):
                ci["pack"](Path(folder) / "none", archive, dict(self.FACTS))
            self.assertFalse(archive.exists())
            if os.geteuid() == 0:
                return  # root 什么都读得到，造不出读取失败。
            locked = make_products(folder) / "noise3.o"
            locked.chmod(0)
            with self.assertRaises(FAILURES):
                ci["pack"](folder, archive, dict(self.FACTS))
            self.assertFalse(archive.exists())

    def test_unusable_description_is_rejected(self):
        with self.packed() as (packed, archive, target, _):
            for text in ("", " ", "{", "null", "[]", "1", '"text"', json.dumps([packed]), json.dumps(self.FACTS),
                         json.dumps(dict(packed, sha256=None)), json.dumps(dict(packed, sha256=""))):
                with self.subTest(text[:20]):
                    self.rejected(text, archive, target)

    def test_every_single_fact_must_match(self):
        with self.packed() as (packed, archive, target, _):
            near = {"commit": "c" * 39 + "d", "xcode": "Xcode 27.2 Build version 27B101", "root": "/work/ios2",
                    "device": "iPhone-17 iOS-26-4", "dd": "/temp/DerivedData2"}
            self.assertEqual(set(near), set(self.FACTS))
            for key, value in near.items():
                with self.subTest(key):
                    self.rejected(json.dumps(dict(packed, **{key: value})), archive, target)
                    self.rejected(json.dumps(packed), archive, target, dict(self.FACTS, **{key: value}))
                    self.rejected(json.dumps({k: v for k, v in packed.items() if k != key}), archive, target)
                    self.rejected(json.dumps(packed), archive, target,
                                  {k: v for k, v in self.FACTS.items() if k != key})
            self.rejected(json.dumps(dict(packed, extra="1")), archive, target)
            self.rejected(json.dumps(packed), archive, target, dict(self.FACTS, extra="1"))
            # 反例都只差一项，原样仍能还原，说明上面不是因为别的原因被拒。
            ci["restore"](json.dumps(packed), dict(self.FACTS), archive, target)

    def test_changed_truncated_or_missing_archive_is_rejected(self):
        with self.packed() as (packed, archive, target, _):
            data = archive.read_bytes()
            middle = len(data) // 2
            for name, bad in {"截断": data[:middle], "少最后一字节": data[:-1], "空文件": b"", "末尾多一字节": data + b"\0",
                              "改一个字节": data[:middle] + bytes([data[middle] ^ 1]) + data[middle + 1:],
                              # gzip 头里的时间不影响解压，只有摘要能发现。
                              "只改文件头": data[:4] + bytes([data[4] ^ 1]) + data[5:]}.items():
                with self.subTest(name):
                    archive.write_bytes(bad)
                    self.rejected(json.dumps(packed), archive, target)
            archive.unlink()
            self.rejected(json.dumps(packed), archive, target)
            archive.mkdir()
            self.rejected(json.dumps(packed), archive, target)

    def test_broken_archive_with_matching_digest_leaves_nothing(self):
        with self.packed() as (packed, archive, target, _):
            data = archive.read_bytes()
            middle = len(data) // 2
            for name, bad in {"不是压缩包": b"not an archive", "空文件": b"", "解到一半截断": data[:middle],
                              "压缩的不是 tar": gzip.compress(b"text" * 999)}.items():
                with self.subTest(name):
                    archive.write_bytes(bad)
                    self.rejected(json.dumps(dict(packed, sha256=digest(archive))), archive, target)

    def test_archive_without_the_products_folder_is_rejected(self):
        with self.packed() as (packed, archive, target, _):
            stray = target.parent / "stray"
            stray.write_bytes(b"x")
            for name in ("Release-iphonesimulator/Couli", PRODUCTS_DIR.name):
                with self.subTest(name):
                    with tarfile.open(archive, "w:gz") as tar:
                        tar.add(stray, name)
                    with self.assertRaises(ValueError):
                        ci["restore"](json.dumps(dict(packed, sha256=digest(archive))), dict(self.FACTS), archive, target)
                    self.assertFalse(os.path.lexists(target / PRODUCTS_DIR))

    def test_existing_products_are_never_mixed_or_removed(self):
        with self.packed() as (packed, archive, target, _):
            existing = target / PRODUCTS_DIR
            existing.mkdir(parents=True)
            good = archive.read_bytes()
            for content in (None, b"old"):
                if content:
                    (existing / "old.o").write_bytes(content)
                before = snapshot(existing)
                for data in (good, good[:len(good) // 2]):
                    archive.write_bytes(data)
                    for sha in (digest(archive), "0" * 64):
                        with self.subTest(content=content, size=len(data), sha=sha[:4]):
                            with self.assertRaises(ValueError):
                                ci["restore"](json.dumps(dict(packed, sha256=sha)), dict(self.FACTS), archive, target)
                            self.assertTrue(existing.is_dir())
                            self.assertEqual(snapshot(existing), before)


class PrebuiltProgram(unittest.TestCase):
    """提速只换首轮的动作。选哪些用例、怎么重试、金额用例怎么判都不变。"""

    def setUp(self):
        self.entries = plan(enumeration(), True, True)["include"]
        self.debug = [e for e in self.entries if e["part"] in ci["DEBUG"]]

    def test_only_the_first_action_differs(self):
        self.assertEqual([e["part"] for e in self.debug], ["packages", "app1", "app2", "ui1", "ui2", "ui3", "ui4"])
        for entry in self.debug:
            with self.subTest(entry["part"]):
                plain, fast = program(entry), program(entry, prebuilt=True)
                self.assertEqual(plain, program(entry, False))
                subprocess.run(["/bin/bash", "-n"], input=fast, text=True, check=True)
                pairs = list(zip(plain.splitlines(), fast.splitlines()))
                self.assertEqual(len(plain.splitlines()), len(fast.splitlines()))
                (old, new), = [(a, b) for a, b in pairs if a != b]
                self.assertIn('-resultBundlePath "$result" -retry-tests-on-failure', old)
                self.assertEqual([(a, b) for a, b in zip(old.split(" "), new.split(" ")) if a != b],
                                 [("test", "test-without-building")])
                self.assertEqual(len(old.split(" ")), len(new.split(" ")))

    def test_compiling_script_keeps_the_original_test_function(self):
        # 核对不上时走这份脚本。除了选择器，test_debug 与 verify.sh 逐字节相同。
        def function(script):
            return script[script.index("\ntest_debug() {\n"):].split("\n}\n", 1)[0]
        original = function(ci["VERIFY"].read_text())
        for entry in self.debug:
            filters = " ".join("-only-testing:" + s for s in entry["select"])
            self.assertEqual(function(program(entry)).replace(" " + filters, "", 1), original)

    def test_visual_build_and_invalid_groups_cannot_use_prebuilt(self):
        visual = [e for e in self.entries if e["part"] in ci["VISUAL"]]
        self.assertEqual(len(visual), 3)
        for entry in (None, *visual, {"part": "app1", "select": ["A/Bad;exit"]}, {"part": "app1", "select": []}):
            with self.subTest(entry), self.assertRaises(ValueError):
                program(entry, prebuilt=True)

    def execute(self, entry, prebuilt, scenario):
        """真实运行 test_debug、report_retried_tests 和汇总，只替身 xcodebuild 与崩溃名单。"""
        script = program(entry, prebuilt)
        setup = script.split('step "快照与 contract.lock')[0].split('step "xcodegen generate"')[0]
        tail = script[script.index('    step "test Debug'):]
        fake = r'''
DEST="platform=iOS Simulator,id=target"
xcodebuild() {
    local call
    call="$(cat "$LOGS/count" 2>/dev/null || echo 0)"
    echo $((call + 1)) >"$LOGS/count"
    printf '%s\n' "$@" >"$LOGS/call-$call"
    case "$SCENARIO-$call" in
        money-0) echo "Test Case '-[T.MoneyTests testFen]' failed (1.0 seconds)."
                 echo "Test Case '-[T.MoneyTests testFen]' passed (1.0 seconds)." ;;
        flaky-0) echo "Test Case '-[T.A testA]' failed (1.0 seconds)."
                 echo "Test Case '-[T.A testA]' passed (1.0 seconds)." ;;
        crash-0|moneycrash-0|red-0|twice-[0-9]) return 65 ;;
    esac
}
crashed_tests_in() {
    case "$SCENARIO" in
        crash|twice) echo "CouliTests/A0/test0" ;;
        moneycrash) echo "CouliTests/MoneyTests/testFen" ;;
    esac
}
'''
        with tempfile.TemporaryDirectory() as dd:
            result = subprocess.run(["/bin/bash", "-c", setup + fake + tail, str(ci["VERIFY"])],
                                    env=dict(os.environ, COULI_DERIVED_DATA=dd, SCENARIO=scenario),
                                    capture_output=True, text=True, timeout=30)
            calls = [p.read_text().replace(dd, "DD").splitlines()
                     for p in sorted((Path(dd) / "verify-logs").glob("call-*"))]
        return result.returncode, calls

    def test_retry_crash_and_money_rules_behave_the_same(self):
        entry = next(e for e in self.debug if e["part"] == "app1")
        for scenario, code, count in (("pass", 0, 1), ("flaky", 0, 1), ("money", 1, 1), ("red", 1, 1),
                                      ("crash", 0, 2), ("moneycrash", 1, 1), ("twice", 1, 3)):
            with self.subTest(scenario):
                plain, fast = (self.execute(entry, prebuilt, scenario) for prebuilt in (False, True))
                self.assertEqual((plain[0], len(plain[1])), (code, count))
                self.assertEqual(plain[1][0][-1], "test")
                plain[1][0][-1] = "test-without-building"
                self.assertEqual(fast, plain)
                first, *reruns = fast[1]
                self.assertEqual([a for a in first if a.startswith("-only-testing:")],
                                 ["-only-testing:" + s for s in entry["select"]])
                self.assertEqual(first[first.index("-retry-tests-on-failure"):][-3:],
                                 ["-test-iterations", "2", "test-without-building"])
                for rerun in reruns:
                    self.assertEqual(rerun[-2:], ["test-without-building", "-only-testing:CouliTests/A0/test0"])
                    self.assertNotIn("-retry-tests-on-failure", rerun)


class PrebuiltJobs(unittest.TestCase):
    """构建机打包、测试机取用的完整流程。只替身脚本执行和取数命令。"""

    def setUp(self):
        self.matrix = plan(enumeration(), True, True)
        self.entries = {e["part"]: e for e in self.matrix["include"]}

    def build(self, host, products=True):
        def run(script, logs):
            self.assertEqual((script, logs), (program(), host.logs))
            logs.mkdir(parents=True)
            (logs / "tests.json").write_text(json.dumps(enumeration()))
            (logs / "visual-groups").write_text("1 1\n")
            if products:
                make_products(host.dd)
        return host.main("build", run)

    @contextlib.contextmanager
    def built(self):
        """构建完成后的上传内容。每次给出一台目录相同、还没有产物的测试机。

        测试机用完就删压缩包，同一份要用几次时，每次先用 self.download 放回去。
        """
        with tempfile.TemporaryDirectory() as folder:
            host = FakeBuildHost(folder)
            products = self.build(host)["products"]
            before = snapshot(host.products)
            shutil.rmtree(host.dd)
            self.archive, self.uploaded = host.archive, host.archive.read_bytes()
            self.neighbour = host.archive.with_name("debug-products.tar.gz.other")
            self.neighbour.write_bytes(b"other")
            yield folder, products, before

    def download(self):
        self.archive.write_bytes(self.uploaded)

    def assertOnlyArchiveRemoved(self):
        self.assertIs(self.present, False, "开始执行时压缩包还在")
        self.assertFalse(os.path.lexists(self.archive))
        self.assertEqual(self.neighbour.read_bytes(), b"other")

    @staticmethod
    def nodes(entry):
        cases = [c for s in entry["select"] for c in CASES if c.startswith(s + "/")]
        return [{"nodeType": "Unit test bundle", "name": c.split("/", 1)[0], "children": [
            {"nodeType": "Test Case", "nodeIdentifier": c.split("/", 1)[1], "result": "Passed"}]} for c in cases]

    def launch(self, host, part, products=None, failure=None):
        """返回执行过的脚本，以及执行时产物目录里的内容。"""
        entry, ran = self.entries[part], []
        if part in ci["DEBUG"] and not host.nodes:
            host.nodes = self.nodes(entry)

        def run(script, logs):
            self.assertEqual(logs, host.logs)
            ran.append((script, snapshot(host.products) if host.products.exists() else None))
            self.present = os.path.lexists(self.archive)
            if failure:
                raise failure
        env = {} if products is None else {"PRODUCTS": products}
        try:
            host.main("test", run, PART=json.dumps(entry), **env)
        finally:
            self.ran = ran
        return ran

    def test_build_publishes_a_description_of_the_real_archive(self):
        with tempfile.TemporaryDirectory() as folder:
            host = FakeBuildHost(folder)
            outputs = self.build(host)
            self.assertEqual(json.loads(outputs["plan"]), self.matrix)
            self.assertEqual(json.loads(outputs["products"]), dict(host.facts(), sha256=digest(host.archive)))
            self.assertEqual(list(outputs), ["plan", "products"])
            self.assertEqual(host.notices, [])
            described = json.loads(outputs["products"])
            self.assertEqual(set(described), {"commit", "xcode", "device", "root", "dd", "sha256"})
            for key, value in described.items():
                self.assertRegex(value, r"\A[0-9a-f]{64}\Z", key)

    def assertNothingRaw(self, host, digests=()):
        """输出和打印里都没有命令输出的原文，也没有片段和路径。

        digests 是调用方已独立核对过的摘要。它们每次不同，可能碰巧含有提交号的前几位，先去掉再搜其余内容。
        """
        shown = "\n".join([*host.outputs.values(), *host.printed])
        for value in digests:
            self.assertRegex(value, r"\A[0-9a-f]{64}\Z")
            shown = shown.replace(value, "<摘要>")
        for raw in (host.COMMIT[:7], "Xcode 27", "27B10", "Build version", "CoreSimulator", "iPhone-17", "iOS-26",
                    host.UDID, str(host.folder), os.getcwd(), "/other/ios", "DerivedData", "HIDDEN"):
            self.assertNotIn(raw, shown)

    def test_descriptions_and_logs_show_no_raw_values(self):
        def nothing(host): pass
        def dirty(host): host.status = b" M HIDDEN.swift\n"
        def commit(host): host.commit = host.COMMIT[:-1] + "1"
        def xcode(host): host.xcode = "Xcode 27.2\nBuild version 27B101\n"
        def device_type(host): host.devices[host.IOS][1]["deviceTypeIdentifier"] += "-Pro"
        def runtime(host): host.devices = {host.IOS[:-1] + "4": host.devices[host.IOS]}
        def no_device(host): host.devices = {host.IOS: []}
        def checkout_path(host): host.cwd = "/other/ios"
        def altered(host): host.archive.write_bytes(b"HIDDEN")
        def no_archive(host): host.archive.unlink()
        def command(host):
            host.broken["git"] = subprocess.CalledProcessError(128, ["git", "rev-parse", "HEAD"], host.COMMIT, "HIDDEN")
        def slow(host): host.broken["xcrun"] = subprocess.TimeoutExpired(["xcrun", "simctl"], 60, host.IOS, "HIDDEN")
        def no_tool(host): host.broken["xcodebuild"] = FileNotFoundError(2, "HIDDEN", str(host.folder))
        def blocked(host): (host.folder / "debug-products").write_text("占住目录名")
        for change in (nothing, dirty, no_device, command, slow, no_tool, blocked):
            with self.subTest("构建机 " + change.__name__), tempfile.TemporaryDirectory() as folder:
                host = FakeBuildHost(folder)
                change(host)
                outputs = self.build(host)
                self.assertEqual("products" in outputs, change is nothing)
                self.assertEqual(json.loads(outputs["plan"]), self.matrix)
                digests = [e["digest"] for e in self.matrix["include"] if "digest" in e]
                if change is nothing:
                    expected = {"commit": mark(host.COMMIT), "xcode": mark("Xcode 27.2 Build version 27B100"),
                                "device": mark(f"{host.PHONE} {host.IOS}"), "root": mark(os.getcwd()),
                                "dd": mark(str(host.dd)), "sha256": digest(host.archive)}
                    self.assertEqual(json.loads(outputs["products"]), expected)
                    digests.extend(expected.values())
                self.assertNothingRaw(host, digests)
        with self.built() as (folder, products, _):
            # 括号里是提示要点到的项，只点真正不同的那一项。
            for change, named in ((nothing, None), (commit, "commit"), (xcode, "xcode"), (device_type, "device"),
                                  (runtime, "device"), (checkout_path, "root"), (dirty, None), (no_device, None),
                                  (altered, None), (no_archive, None), (command, None), (slow, None), (no_tool, None)):
                with self.subTest("测试机 " + change.__name__):
                    self.download()
                    host = FakeBuildHost(folder)
                    change(host)
                    self.launch(host, "app1", products)
                    shutil.rmtree(host.dd, ignore_errors=True)
                    self.assertEqual(len(host.notices), 0 if change is nothing else 1)
                    self.assertEqual(re.findall(r"编译环境不同：([^）]*)", "".join(host.notices)), [named] if named else [])
                    self.assertNothingRaw(host)
            with self.subTest("测试机 DerivedData 路径不同"):
                self.download()
                host = FakeBuildHost(folder, dd="DerivedData2")
                self.launch(host, "app1", products)
                self.assertEqual(re.findall(r"编译环境不同：([^）]*)", "".join(host.notices)), ["dd"])
                self.assertNothingRaw(host)

    def test_pack_failure_keeps_the_build_green_without_products(self):
        def dirty(host): host.status = b"M  A.swift\n"
        def no_archive_path(host): del host.env["PRODUCTS_ARCHIVE"]
        def no_device(host): del host.env["COULI_SIM_DESTINATION"]
        def command(host): host.broken["git"] = subprocess.CalledProcessError(128, "git")
        def slow(host): host.broken["xcrun"] = subprocess.TimeoutExpired("xcrun", 60)
        def no_tool(host): host.broken["xcodebuild"] = FileNotFoundError("xcodebuild")
        def blocked(host): (host.folder / "debug-products").write_text("占住目录名")
        def no_products(host): pass
        for change in (dirty, no_archive_path, no_device, command, slow, no_tool, blocked, no_products):
            with self.subTest(change.__name__), tempfile.TemporaryDirectory() as folder:
                host = FakeBuildHost(folder)
                change(host)
                outputs = self.build(host, products=change is not no_products)
                self.assertEqual({k: json.loads(v) for k, v in outputs.items()}, {"plan": self.matrix})
                self.assertEqual(len(host.notices), 1)
                self.assertFalse(host.archive.exists())

    def test_real_build_failure_is_still_red_and_publishes_nothing(self):
        # 只有打包这一段可以失败。构建或枚举出错不能被一并吞掉。
        for failure in (SystemExit(1), OSError("构建"), ValueError("枚举")):
            with self.subTest(repr(failure)), tempfile.TemporaryDirectory() as folder:
                host = FakeBuildHost(folder)
                make_products(host.dd)

                def run(script, logs):
                    raise failure
                with self.assertRaises(type(failure)):
                    host.main("build", run)
                self.assertEqual(host.outputs, {})
                self.assertFalse(host.archive.exists())

    def test_every_debug_group_runs_the_verified_products(self):
        with self.built() as (folder, products, before):
            for part in ci["DEBUG"]:
                with self.subTest(part):
                    self.download()
                    host = FakeBuildHost(folder)
                    self.assertEqual(self.launch(host, part, products), [(program(self.entries[part], True), before)])
                    self.assertEqual((host.outputs, host.notices), ({part: "0"}, []))
                    shutil.rmtree(host.dd)
                    self.assertOnlyArchiveRemoved()

    def test_any_mismatch_compiles_exactly_as_before(self):
        def commit(host): host.commit = host.COMMIT[:-1] + "1"
        def dirty(host): host.status = b" M App/Sources/A.swift\n"
        def xcode(host): host.xcode = "Xcode 27.2\nBuild version 27B101\n"
        def device_type(host): host.devices[host.IOS][1]["deviceTypeIdentifier"] += "-Pro"
        def runtime(host): host.devices = {host.IOS[:-1] + "4": host.devices[host.IOS]}
        def no_device(host): host.devices = {}
        def no_destination(host): del host.env["COULI_SIM_DESTINATION"]
        def checkout_path(host): host.cwd = "/other/ios"
        def altered(host): host.archive.write_bytes(host.archive.read_bytes()[:-1] + b"x")
        def truncated(host): host.archive.write_bytes(host.archive.read_bytes()[:5000])
        def not_downloaded(host): host.archive.unlink()
        def no_archive_path(host): del host.env["PRODUCTS_ARCHIVE"]
        def command(host): host.broken["git"] = subprocess.CalledProcessError(128, "git")
        def slow(host): host.broken["xcrun"] = subprocess.TimeoutExpired("xcrun", 60)
        def no_tool(host): host.broken["xcodebuild"] = FileNotFoundError("xcodebuild")
        with self.built() as (folder, products, _):
            for change in (commit, dirty, xcode, device_type, runtime, no_device, no_destination, checkout_path, altered,
                           truncated, not_downloaded, no_archive_path, command, slow, no_tool):
                with self.subTest(change.__name__):
                    self.download()
                    host = FakeBuildHost(folder)
                    change(host)
                    self.compiles_itself(host, products)
                    if change is no_archive_path:
                        self.assertEqual(self.archive.read_bytes(), self.uploaded)  # 不知道路径，不猜着删。
                    else:
                        self.assertOnlyArchiveRemoved()
            with self.subTest("DerivedData 路径不同"):
                self.download()
                self.compiles_itself(FakeBuildHost(folder, dd="DerivedData2"), products)
                self.assertOnlyArchiveRemoved()
            for name, text in (("没有收到说明", None), ("说明为空", ""), ("说明损坏", products[:-1])):
                with self.subTest(name):
                    self.download()
                    self.compiles_itself(FakeBuildHost(folder), text)
                    self.assertOnlyArchiveRemoved()
            with self.subTest("产物目录已存在"):
                self.download()
                host = FakeBuildHost(folder)
                host.products.mkdir(parents=True)
                (host.products / "old.o").write_bytes(b"old")
                before = snapshot(host.products)
                self.assertEqual(self.launch(host, "app1", products), [(program(self.entries["app1"]), before)])
                self.assertEqual((host.outputs, len(host.notices)), ({"app1": "0"}, 1))
                self.assertOnlyArchiveRemoved()

    def test_intact_archive_without_a_description_is_not_used(self):
        # 上传或下载没成功时，工作流传来空说明。即使压缩包碰巧完好，也不能取用。
        with self.built() as (folder, products, _):
            for part in ci["DEBUG"]:
                for text in ("", " ", "\n\t "):
                    with self.subTest(part=part, text=text):
                        self.download()
                        host = FakeBuildHost(folder)
                        self.assertEqual(digest(host.archive), json.loads(products)["sha256"])
                        self.assertEqual(self.launch(host, part, text), [(program(self.entries[part]), None)])
                        self.assertFalse(os.path.lexists(host.products))
                        self.assertEqual((host.outputs, len(host.notices)), ({part: "0"}, 1))
                        self.assertOnlyArchiveRemoved()
            # 同一个压缩包配上原来的说明就能用，证明上面只因说明为空才被拒。
            self.download()
            self.assertEqual(self.launch(FakeBuildHost(folder), "app1", products)[0][0],
                             program(self.entries["app1"], True))

    def test_archive_that_cannot_be_removed_changes_nothing(self):
        def lines(host):
            return [re.sub(r"\d+", "N", line) for line in host.printed]  # 用时每次不同。
        with self.built() as (folder, products, before):
            fast = [(program(self.entries["app1"], True), before)]
            normal = {}
            for text in (products, ""):
                self.download()
                host = FakeBuildHost(folder)
                self.launch(host, "app1", text)
                normal[text] = lines(host)
                shutil.rmtree(host.dd, ignore_errors=True)
            with self.subTest("是个目录"):
                if self.archive.exists():
                    self.archive.unlink()
                self.archive.mkdir()
                (self.archive / "inner").write_bytes(b"inner")
                self.compiles_itself(FakeBuildHost(folder), products)
                host = FakeBuildHost(folder)
                self.compiles_itself(host, "")
                self.assertEqual(lines(host), normal[""])
                self.assertEqual((self.archive / "inner").read_bytes(), b"inner")
                shutil.rmtree(self.archive)
            if os.geteuid() == 0:
                return  # root 不受目录权限限制，造不出删不掉的文件。
            self.download()
            self.archive.parent.chmod(0o555)
            try:
                with self.subTest("没有权限，未取用"):
                    host = FakeBuildHost(folder)
                    self.compiles_itself(host, "")
                    self.assertEqual(lines(host), normal[""])
                with self.subTest("没有权限，已取用"):
                    host = FakeBuildHost(folder)
                    self.assertEqual(self.launch(host, "app1", products), fast)
                    self.assertEqual((host.outputs, lines(host)), ({"app1": "0"}, normal[products]))
                self.assertEqual(self.archive.read_bytes(), self.uploaded)
            finally:
                self.archive.parent.chmod(0o755)

    def compiles_itself(self, host, products):
        self.assertEqual(self.launch(host, "app1", products), [(program(self.entries["app1"]), None)])
        self.assertEqual(host.outputs, {"app1": "0"})
        self.assertEqual(len(host.notices), 1)

    def test_failed_or_incomplete_fast_run_is_not_retried_by_compiling(self):
        # 测试已经开跑后再失败就是红。回头编译重跑等于多给一次机会，金额用例也会跟着多重试。
        with self.built() as (folder, products, _):
            for failure in (SystemExit(65), OSError("bash"), None):
                with self.subTest(repr(failure)):
                    self.download()
                    host = FakeBuildHost(folder)
                    if failure is None:
                        host.nodes = self.nodes(self.entries["app1"])[1:]  # 漏跑一条，执行清单核对必须报错。
                    with self.assertRaises(type(failure) if failure else ValueError):
                        self.launch(host, "app1", products, failure)
                    self.assertEqual([script for script, _ in self.ran], [program(self.entries["app1"], True)])
                    self.assertEqual(host.outputs, {})
                    shutil.rmtree(host.dd)

    def test_visual_groups_never_touch_the_products(self):
        def forbidden(*_):
            raise AssertionError("视觉组不应取用产物")
        with self.built() as (folder, products, _):
            for part in ci["VISUAL"]:
                with self.subTest(part), patch.dict(ci["main"].__globals__, build_facts=forbidden, restore=forbidden):
                    host = FakeBuildHost(folder)
                    self.assertEqual(self.launch(host, part, products), [(program(self.entries[part]), None)])
                    self.assertEqual((host.outputs, host.notices), ({part: "0"}, []))
                    self.assertEqual(self.archive.read_bytes(), self.uploaded)


def load_workflow(path=".github/workflows/ci.yml"):
    """只认这份工作流用到的写法：缩进的映射和列表、整段文字、锚点。值保留原文。"""
    anchors = {}

    def depth(line):
        return len(line) - len(line.lstrip())

    def value(text, rest):
        text = re.sub(r"\s+#.*$", "", text.strip())
        if text.startswith("*"):
            return anchors[text[1:]]
        if text.startswith("&"):
            name, _, text = text[1:].partition(" ")
            anchors[name] = value(text, rest)
            return anchors[name]
        if text[:1] in ("|", ">"):
            return ("\n" if text[0] == "|" else " ").join(line.strip() for line in rest)
        return text if text else block(rest) if rest else None

    def block(lines):
        heads = [i for i, line in enumerate(lines) if depth(line) == depth(lines[0])] + [len(lines)]
        chunks = [lines[a:b] for a, b in zip(heads, heads[1:])]
        if not lines[0].lstrip().startswith("- "):
            parts = [(chunk[0].strip().partition(":"), chunk[1:]) for chunk in chunks]
            keys = [head[0] for head, _ in parts]
            assert len(keys) == len(set(keys)), f"重复的键 {keys}"
            return {head[0]: value(head[2], rest) for head, rest in parts}
        items = []
        for first, *rest in chunks:
            text = first.strip()[2:]
            plain = text[0] in "&*" or not re.match(r"[\w-]+:(\s|$)", text)
            items.append(value(text, rest) if plain else block([first.replace("- ", "  ", 1), *rest]))
        return items

    return block([line for line in Path(path).read_text().splitlines()
                  if line.strip() and not line.lstrip().startswith("#")])


class PrebuiltWorkflow(unittest.TestCase):
    """上传和下载只是可以失败的旁路，必过的 verify 检查一个字不变。"""
    ARCHIVE = "${{ runner.temp }}/debug-products/debug-products.tar.gz"
    DERIVED = "${{ runner.temp }}/DerivedData"
    # 这两步允许失败，outcome 才是真实结果，conclusion 会显示成功。
    UPLOADED = "${{ steps.upload.outcome == 'success' && steps.verify.outputs.products || '' }}"
    FETCHED = "${{ steps.fetch.outcome == 'success' && needs.build.outputs.products || '' }}"

    def setUp(self):
        self.workflow = load_workflow()
        self.jobs = self.workflow["jobs"]

    def only(self, job, action):
        steps = self.jobs[job]["steps"]
        (index,) = [i for i, s in enumerate(steps) if s.get("uses", "").startswith(action)]
        return index, {k: v for k, v in steps[index].items() if k != "name"}

    def named(self, job, name):
        steps = self.jobs[job]["steps"]
        (index,) = [i for i, s in enumerate(steps) if s.get("name") == name]
        return index, steps[index]

    def test_build_uploads_only_a_verified_archive_and_may_fail(self):
        self.assertEqual(self.jobs["build"]["outputs"], {"plan": "${{ steps.verify.outputs.plan }}",
                                                        "products": self.UPLOADED})
        index, verify = self.named("build", "Verify builds and enumerate tests")
        self.assertEqual(verify["id"], "verify")
        self.assertNotIn("if", verify)
        self.assertEqual(verify["env"], {"COULI_DERIVED_DATA": self.DERIVED, "PRODUCTS_ARCHIVE": self.ARCHIVE,
                                         "REBATE_PLATFORM_DIR": "${{ github.workspace }}/rebate-platform",
                                         "COULI_DIR": "${{ github.workspace }}/couli"})
        self.assertEqual(self.only("build", "actions/upload-artifact"), (index + 1, {
            "id": "upload", "uses": "actions/upload-artifact@v7", "if": "steps.verify.outputs.products != ''",
            "continue-on-error": "true", "timeout-minutes": "5",
            "with": {"name": "debug-products", "path": self.ARCHIVE, "if-no-files-found": "error",
                     "retention-days": "3", "compression-level": "0", "overwrite": "true"}}))

    def test_debug_groups_download_before_running_and_may_fail(self):
        index, download = self.only("tests", "actions/download-artifact")
        condition = re.sub(r"\s", "", re.sub(r"^\$\{\{(.*)\}\}$", r"\1", download.pop("if")))
        built, groups = sorted(condition.split("&&"), reverse=True)
        self.assertEqual(built, "needs.build.outputs.products!=''")
        found = re.fullmatch(r"contains\(fromJSON\('(.+)'\),matrix\.part\)", groups)
        self.assertEqual(json.loads(found.group(1)), list(ci["DEBUG"]))
        self.assertEqual(download, {"id": "fetch", "uses": "actions/download-artifact@v8",
                                    "continue-on-error": "true", "timeout-minutes": "5",
                                    "with": {"name": "debug-products", "path": "${{ runner.temp }}/debug-products"}})
        position, run = self.named("tests", "Run tests")
        self.assertLess(index, position)
        self.assertEqual(run, {"name": "Run tests", "id": "run", "working-directory": "ios",
                               "run": "python3 -I -B tools/ci/hosted-verify.py test",
                               "env": {"COULI_DERIVED_DATA": self.DERIVED, "PART": "${{ toJSON(matrix) }}",
                                       "PRODUCTS": self.FETCHED,
                                       "PRODUCTS_ARCHIVE": self.ARCHIVE}})

    def test_job_time_limits_are_unchanged(self):
        self.assertEqual({job: data["timeout-minutes"] for job, data in self.jobs.items()},
                         {"build": "150", "tests": "330", "verify": "5"})

    def test_required_check_and_triggers_are_untouched(self):
        self.assertEqual(self.workflow["on"], {"pull_request": None, "push": {"branches": "[main]"}})
        self.assertEqual(list(self.jobs), ["build", "tests", "verify"])
        self.assertEqual(self.jobs["tests"]["needs"], "build")
        self.assertEqual(self.jobs["verify"], {
            "needs": "[build, tests]", "if": "always()", "runs-on": "ubuntu-latest", "timeout-minutes": "5",
            "steps": [{"uses": "actions/checkout@v4",
                       "with": {"persist-credentials": "false", "sparse-checkout": "tools/ci"}},
                      {"name": "Check complete test coverage",
                       "env": {"BUILT": "${{ needs.build.result }}", "TESTED": "${{ needs.tests.result }}",
                               "PLAN": "${{ needs.build.outputs.plan }}",
                               "RESULTS": "${{ toJSON(needs.tests.outputs) }}"},
                       "run": "python3 -I -B tools/ci/hosted-verify.py check"}]})

    def test_only_diagnostics_upload_and_download_may_fail(self):
        def tolerant(step):
            return "continue-on-error" in step
        found = {job: [s.get("uses") or s["name"] for s in data["steps"] if tolerant(s)]
                 for job, data in self.jobs.items()}
        self.assertEqual(found, {"build": ["actions/upload-artifact@v7", "Show simulator shutdowns"],
                                 "tests": ["actions/download-artifact@v8", "Show simulator shutdowns"], "verify": []})
        lines = [line for line in Path(".github/workflows/ci.yml").read_text().splitlines()
                 if not line.lstrip().startswith("#")]
        self.assertEqual(sum("continue-on-error" in line for line in lines), 3)


if __name__ == "__main__":
    unittest.main()
