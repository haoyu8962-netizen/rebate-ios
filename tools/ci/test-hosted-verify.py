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


RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"


class FakeRuntimeHost:
    """按调用次数推进的假托管机：xcodebuild 导出、simctl 登记、映像文件、sudo 和 10 秒一次的等待。"""

    def __init__(self, *, auto=None, change=None, unmounted=False, late=0, delete_code=0, delete_after=1, image_after=0,
                 revive=False, images=1, added="Disk Image", ready_after=0, relapse=False, list_errors=0, mounted=True,
                 environment="github-hosted", sudo=True, export_error=None):
        self.__dict__.update(locals())
        self.table, self.calls, self.image, self.output = {}, [], False, ""
        self.clock = self.lists = self.deletes = self.restarted = 0
        self.exported = False

    def register(self, kind, **change):
        uid = f"{len(self.table) + self.deletes:08X}-2222-3333-4444-555555555555"
        entry = dict(identifier=uid, runtimeIdentifier=RUNTIME, build="23F73", deletable=True, kind=kind, state="Ready",
                     path=f"/assets/{kind}.dmg")
        entry.update(change)
        self.table[uid] = {k: v for k, v in entry.items() if v is not None}

    def auto_register(self):
        change = dict(self.change or {})
        if self.unmounted:
            change["runtimeIdentifier"] = None
        self.register(self.auto, **change)
        self.image = self.auto != "Disk Image"

    def names(self):
        words = ("add", "delete", "kickstart")
        return [w for c in self.calls for w in words if w in c]

    def query(self, args, timeout):
        assert args[:2] == ["xcrun", "simctl"] and args[-1] == "-j" and timeout == 30, args
        if args[2:4] == ["list", "runtimes"]:
            return json.dumps({"runtimes": [{"identifier": RUNTIME}] if self.mounted else []})
        assert args[2:4] == ["runtime", "list"], args
        if self.restarted:
            self.restarted += 1
            if self.restarted - 2 < self.list_errors:
                raise subprocess.CalledProcessError(1, args)
            for entry in self.table.values():
                entry["state"] = "Ready" if self.restarted - 2 >= self.ready_after else "Mounting"
        elif self.exported:
            self.lists += 1
            if self.auto and self.late and self.lists == self.late + 1:
                self.auto_register()
            elif self.revive and self.image and not self.table and self.lists % 2:
                self.auto_register()
            if self.deletes and self.lists > self.image_after:
                self.image = False
        return json.dumps(self.table)

    def run(self, args, check=False, **_):
        code = 0
        if args == ["sudo", "-n", "true"]:
            code = 0 if self.sudo else 1
        elif args[:4] == ["sudo", "-n", "test", "-e"]:
            code = 0 if self.image else 1
        else:
            self.calls.append(args)
            if args[0] == "xcodebuild":
                if self.export_error:
                    raise self.export_error
                folder = Path(args[-1]) / "iphonesimulator_26.5_23F73.exportedBundle/Restore"
                folder.mkdir(parents=True)
                for n in range(self.images):
                    with (folder / f"runtime {n}.dmg").open("wb") as image:
                        image.truncate(120 * 1024 * 1024)
                self.exported = True
                if self.auto and not self.late:
                    self.auto_register()
                return subprocess.CompletedProcess(args, 0, "Downloading iOS 26.5 Simulator (23F73) (arm64): Done.\n".encode())
            if args[1:4] == ["simctl", "runtime", "delete"]:
                self.deletes += 1
                assert self.table[args[4]]["kind"] != "Disk Image"
                if self.deletes >= self.delete_after:
                    del self.table[args[4]]
                    self.image = self.image and self.image_after > 0
                code = self.delete_code
            elif args[1:4] == ["simctl", "runtime", "add"]:
                assert not self.table and not self.image and Path(args[4]).is_file()
                self.register(self.added)
            elif "kickstart" in args:
                assert args == ["sudo", "-n", "launchctl", "kickstart", "-k", "system/com.apple.CoreSimulator.simdiskimaged"]
                self.restarted = 1
                if self.relapse:
                    self.register("Patchable Cryptex Disk Image")
            else:
                assert args == ["xcrun", "simctl", "runtime", "scan-and-mount"], args
        if check and code:
            raise subprocess.CalledProcessError(code, args)
        return subprocess.CompletedProcess(args, code)

    def sleep(self, seconds):
        self.clock += seconds

    def prepare(self):
        prepare, output = ci["prepare_runtime"], io.StringIO()
        try:
            with patch.object(subprocess, "run", side_effect=self.run), patch("time.sleep", side_effect=self.sleep), \
                    patch.object(subprocess, "check_output", side_effect=self.query), \
                    patch.dict(os.environ, RUNNER_ENVIRONMENT=self.environment), contextlib.redirect_stdout(output), \
                    patch.dict(prepare.__globals__, mounted_bundle=lambda info, _: bool(info["runtimes"])):
                prepare(RUNTIME)
        finally:
            self.output = output.getvalue()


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

    def test_install_registers_only_the_exported_image(self):
        host = FakeRuntimeHost()
        host.prepare()
        exports = [c for c in host.calls if c[0] == "xcodebuild"]
        self.assertEqual([c[:-1] for c in exports], [["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", "26.5",
                                                     "-architectureVariant", "arm64", "-exportPath"]])
        self.assertFalse(Path(exports[0][-1]).exists())
        self.assertEqual(host.names(), ["add", "kickstart"])
        self.assertEqual([e["kind"] for e in host.table.values()], ["Disk Image"])
        for images in (0, 2):
            host = FakeRuntimeHost(images=images)
            with self.assertRaisesRegex(ValueError, "应有一个运行时映像"):
                host.prepare()
            self.assertEqual(host.names(), [])

    def test_existing_runtime_is_only_checked(self):
        host = FakeRuntimeHost()
        host.register("Patchable Cryptex Disk Image")
        host.prepare()
        self.assertEqual(host.calls, [])
        for change in (dict(state="Unusable"), dict(runtimeIdentifier=RUNTIME + "0")):
            host = FakeRuntimeHost(environment="self-hosted")
            host.register("Disk Image", **change)
            with self.assertRaises(ValueError):
                host.prepare()
            self.assertEqual(host.calls, [])

    def test_export_registration_is_cleared_before_adding(self):
        cases = {
            "一次删净": {},
            "删净了但退出 30": dict(delete_code=30),
            "删除推迟": dict(delete_after=3, delete_code=1),
            "登记先消失，映像晚些才清理": dict(image_after=4),
            "映像还在时又被登记": dict(image_after=4, revive=True),
            "还没挂载，没有 runtimeIdentifier": dict(unmounted=True),
            "登记比导出命令晚到": dict(late=1),
        }
        for name, options in cases.items():
            with self.subTest(name):
                host = FakeRuntimeHost(auto="Patchable Cryptex Disk Image", **options)
                host.prepare()
                names = host.names()
                self.assertIn("delete", names)
                self.assertEqual(names[-2:], ["add", "kickstart"])
                self.assertEqual([e["kind"] for e in host.table.values()], ["Disk Image"])
                self.assertFalse(host.image)

    def test_unclear_or_leftover_registration_stops_before_adding(self):
        cases = {
            "一直删不掉": dict(delete_after=99),
            "映像一直在": dict(image_after=99),
            "受保护": dict(change=dict(deletable=False)),
            "自动登记成普通磁盘映像": dict(auto="Disk Image"),
            "版本对不上": dict(change=dict(build="23F99")),
        }
        for name, options in cases.items():
            with self.subTest(name):
                host = FakeRuntimeHost(**{"auto": "Patchable Cryptex Disk Image", **options})
                with self.assertRaises(ValueError):
                    host.prepare()
                self.assertNotIn("add", host.names())
                self.assertLessEqual(host.clock, 300)
                if name in ("受保护", "自动登记成普通磁盘映像", "版本对不上"):
                    self.assertNotIn("delete", host.names())

    def test_registration_that_existed_before_the_export_is_never_deleted(self):
        host = FakeRuntimeHost(auto="Patchable Cryptex Disk Image")
        host.register("Patchable Cryptex Disk Image", runtimeIdentifier=None)
        with self.assertRaisesRegex(ValueError, "保持原状"):
            host.prepare()
        self.assertEqual(host.names(), [])

    def test_runtime_is_rechecked_after_restarting_the_image_service(self):
        host = FakeRuntimeHost(ready_after=5, list_errors=2)
        host.prepare()
        self.assertEqual(host.names(), ["add", "kickstart"])
        for name, options in {
            "重启后又多出一条登记": dict(relapse=True),
            "一直没就绪": dict(ready_after=99),
            "按 Cryptex 挂载": dict(added="Patchable Cryptex Disk Image"),
            "查不到可用的运行时": dict(mounted=False),
        }.items():
            with self.subTest(name):
                host = FakeRuntimeHost(**options)
                with self.assertRaisesRegex(ValueError, "120 秒"):
                    host.prepare()

    def test_install_needs_a_hosted_runner_with_sudo_and_keeps_export_output(self):
        host = FakeRuntimeHost(environment="self-hosted")
        with self.assertRaises(ValueError):
            host.prepare()
        self.assertEqual(host.calls, [])
        host = FakeRuntimeHost(sudo=False)
        with self.assertRaises(subprocess.CalledProcessError):
            host.prepare()
        self.assertEqual(host.calls, [])
        for error in (subprocess.CalledProcessError(70, "xcodebuild", output=b"0.1%\r0.2%\nNo space left"),
                      subprocess.TimeoutExpired("xcodebuild", 1200, output=b"0.1%\r0.2%\nNo space left"),
                      subprocess.TimeoutExpired("xcodebuild", 1200)):
            host = FakeRuntimeHost(export_error=error)
            with self.assertRaises(type(error)):
                host.prepare()
            self.assertEqual(host.names(), [])
            self.assertEqual("No space left" in host.output, error.output is not None)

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


if __name__ == "__main__":
    unittest.main()
