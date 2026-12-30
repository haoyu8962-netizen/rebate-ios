"""APP-14 本机启动器回归。设备、命令和安装均为替身，记录与导出文件只在临时目录。"""

from contextlib import ExitStack, redirect_stdout
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


PREVIEW = Path(__file__).resolve().parents[1] / "Preview" / "preview.py"
RUNTIME_26 = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
RUNTIME_27 = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
DEVICE_NAME = "凑狸联调（本地样例）"
BUNDLE = "com.couli.localchecks.sample"
SAVED = "00000000-1111-4222-8333-444444444444"
OTHER = "00000000-1111-4222-8333-555555555555"
CREATED = "00000000-1111-4222-8333-666666666666"


def device(udid=SAVED, name=DEVICE_NAME, available=True):
    return {
        "name": name, "udid": udid, "isAvailable": available, "state": "Shutdown",
        "deviceTypeIdentifier": DEVICE_TYPE,
    }


def contents(folder):
    return {p.relative_to(folder): p.read_bytes() for p in folder.rglob("*") if p.is_file()}


class PreviewTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        root = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="couli-fake-"))).resolve()
        self.home = root / "本机样例"
        self.home.mkdir()
        self.card = self.home / "Library/Application Support/CouliLocalCheckPreview1/device.json"
        self.base = root / "体验包"
        self.base.mkdir()
        self.package = self.base / "LocalCheckSimulator.zip"
        with zipfile.ZipFile(self.package, "w") as archive:
            archive.writestr("LocalCheck.app/sample.txt", b"fake payload")
        self.checksum = self.base / "LocalCheckSimulator.sha256"
        digest = hashlib.sha256(self.package.read_bytes()).hexdigest()
        self.checksum.write_text(f"{digest}  {self.package.name}\n", encoding="utf-8")

        self.data = root / "模拟器数据"
        self.exports = self.data / "Library/Application Support/LocalCheck"
        self.exports.mkdir(parents=True)
        for name in ("LocalCheck.csv", "LocalCheck.json", "last-run.json", "keep.txt"):
            (self.exports / name).write_bytes(("sample " + name).encode())

        self.available = {RUNTIME_26: True, RUNTIME_27: True}
        self.devices = {RUNTIME_26: [], RUNTIME_27: []}
        stack.enter_context(patch.dict(os.environ, {"HOME": str(self.home)}))
        stack.enter_context(patch.object(Path, "home", return_value=self.home))
        # 在导入时就禁止子进程，即便启动器改成直接调 subprocess 也不能碰真实模拟器。
        for name in ("run", "Popen"):
            stack.enter_context(patch.object(subprocess, name, side_effect=AssertionError("不允许真实命令")))
        spec = importlib.util.spec_from_file_location("couli_local_preview_test", PREVIEW)
        self.preview = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.preview)
        stack.enter_context(patch.object(self.preview, "BASE", self.base))
        self.sim = stack.enter_context(patch.object(self.preview, "sim", side_effect=self.fake_sim))
        self.run_command = stack.enter_context(patch.object(self.preview, "run", side_effect=self.fake_run))
        self.install = stack.enter_context(patch.object(self.preview, "install", autospec=True))

    def fake_sim(self, command, *args, **_kwargs):
        if command == "list":
            runtimes = []
            for identifier, available in self.available.items():
                version = identifier.split("iOS-")[-1].replace("-", ".")
                item = {
                    "name": "iOS " + version, "identifier": identifier,
                    "version": version, "isAvailable": available,
                }
                if not available:
                    item["availabilityError"] = "synthetic unavailable runtime"
                if available or "available" not in args:
                    runtimes.append(item)
            # 无可用设备的运行时仍可在 devices 映射里留下空键。
            devices = {
                runtime: [d for d in rows if d["isAvailable"] or "available" not in args]
                for runtime, rows in self.devices.items()
            }
            result = {"devices": devices, "runtimes": runtimes}
            for section in ("devices", "runtimes"):
                if section in args:
                    result = {section: result[section]}
            return json.dumps(result, ensure_ascii=False)
        if command == "create":
            runtime = args[-1]
            self.devices.setdefault(runtime, []).append(device(CREATED))
            return CREATED
        if command == "get_app_container":
            return str(self.data)
        if command in ("bootstatus", "launch"):
            return ""
        self.fail(f"意外的模拟器操作 {command!r} {args!r}")

    def fake_run(self, *args, **_kwargs):
        if args == ("/usr/sbin/sysctl", "-n", "hw.optional.arm64"):
            return "1"
        if args[:1] == ("/usr/bin/open",):
            return ""
        self.fail(f"意外的系统命令 {args!r}")

    def save(self, udid=SAVED, runtime=RUNTIME_26):
        self.card.parent.mkdir(parents=True, exist_ok=True)
        # 非默认空白可识别用同样字段悄悄重写记录的情况。
        self.card.write_text(json.dumps({"runtime": runtime, "udid": udid}) + "\n\n", encoding="utf-8")

    def invoke(self, *options):
        with patch.object(sys, "argv", [str(PREVIEW), *options]), redirect_stdout(io.StringIO()):
            return self.preview.main()

    def assert_rejected(self, *options):
        try:
            result = self.invoke(*options)
        except (OSError, ValueError, KeyError, TypeError, EOFError):
            return
        except SystemExit as exc:
            self.assertNotIn(exc.code, (None, 0))
            return
        self.assertIsInstance(result, int, "无法继续时启动入口应报告失败")
        self.assertNotEqual(result, 0)

    def operations(self):
        return [entry.args for entry in self.sim.call_args_list if entry.args[0] != "list"]

    def finder(self):
        return [entry.args for entry in self.run_command.call_args_list if entry.args[0] == "/usr/bin/open"]

    def assert_inert_failure(self, *options):
        before = contents(self.home), contents(self.data)
        try:
            self.assert_rejected(*options)
        finally:
            self.assertEqual(self.operations(), [], "只允许查询设备和运行时")
            self.install.assert_not_called()
            self.assertEqual(self.finder(), [])
            self.assertEqual((contents(self.home), contents(self.data)), before)

    def test_results_before_first_launch_does_not_adopt_another_device(self):
        self.devices[RUNTIME_27] = [device(OTHER)]
        self.assert_inert_failure("--results")
        self.assertFalse(self.card.exists())

    def test_results_missing_recorded_device_does_not_create_replacement(self):
        self.save()
        self.assert_inert_failure("--results")

    def test_results_rejects_unavailable_device(self):
        self.save()
        self.devices[RUNTIME_26] = [device(available=False)]
        self.assert_inert_failure("--results")

    def test_results_rejects_same_name_with_different_uuid(self):
        self.save()
        self.devices[RUNTIME_26] = [device(OTHER)]
        self.assert_inert_failure("--results")

    def test_results_rejects_right_uuid_with_nearby_name(self):
        self.save()
        self.devices[RUNTIME_26] = [device(name=DEVICE_NAME + " 副本")]
        self.assert_inert_failure("--results")

    def test_results_rejects_device_from_different_runtime(self):
        self.save()
        self.devices[RUNTIME_27] = [device()]
        self.assert_inert_failure("--results")

    def test_results_rejects_unavailable_runtime_even_if_device_is_listed(self):
        self.save()
        self.available[RUNTIME_26] = False
        self.devices[RUNTIME_26] = [device()]
        self.assert_inert_failure("--results")

    def test_results_rejects_bad_uuid_without_repairing_record(self):
        self.save(udid="not-a-uuid")
        self.devices[RUNTIME_26] = [device()]
        self.assert_inert_failure("--results")

    def test_results_rejects_damaged_record_without_replacing_it(self):
        self.save()
        self.card.write_bytes(b"{broken")
        self.assert_inert_failure("--results")

    def test_results_boots_only_selected_device_and_reveals_existing_export(self):
        self.save()
        self.devices[RUNTIME_26] = [device()]
        self.devices[RUNTIME_27] = [device(OTHER)]
        before = contents(self.home), contents(self.data)
        self.invoke("--results")
        self.assertEqual(self.operations(), [
            ("bootstatus", SAVED, "-b"),
            ("get_app_container", SAVED, BUNDLE, "data"),
        ])
        self.install.assert_not_called()
        self.assertEqual(self.finder(), [("/usr/bin/open", "-R", str(self.exports / "LocalCheck.csv"))])
        self.assertEqual((contents(self.home), contents(self.data)), before)

    def test_results_missing_export_does_not_reinstall_or_recreate_files(self):
        self.save()
        self.devices[RUNTIME_26] = [device()]
        (self.exports / "LocalCheck.csv").unlink()
        before = contents(self.home), contents(self.data)
        self.assert_rejected("--results")
        self.assertEqual(self.operations(), [
            ("bootstatus", SAVED, "-b"),
            ("get_app_container", SAVED, BUNDLE, "data"),
        ])
        self.install.assert_not_called()
        self.assertEqual(self.finder(), [])
        self.assertEqual((contents(self.home), contents(self.data)), before)

    def assert_launch(self, selected, create_on=None):
        self.invoke("--headless")
        expected = []
        if create_on:
            expected.append(("create", DEVICE_NAME, DEVICE_TYPE, create_on))
        expected += [
            ("bootstatus", selected, "-b"),
            ("launch", "--terminate-running-process", selected, BUNDLE),
        ]
        self.assertEqual(self.operations(), expected)
        self.install.assert_called_once_with(selected, self.package)
        self.assertEqual(self.finder(), [])
        record = json.loads(self.card.read_text(encoding="utf-8"))
        self.assertEqual(record["udid"], selected)
        if create_on:
            self.assertEqual(record["runtime"], create_on)

    def test_launch_reuses_recorded_26_even_with_27_available(self):
        self.save()
        self.devices[RUNTIME_26] = [device()]
        self.devices[RUNTIME_27] = [device(OTHER)]
        self.assert_launch(SAVED)
        self.assertEqual(json.loads(self.card.read_text(encoding="utf-8"))["runtime"], RUNTIME_26)

    def test_first_launch_prefers_27_when_both_are_available(self):
        self.assert_launch(CREATED, RUNTIME_27)

    def test_first_launch_uses_26_if_it_is_the_only_runtime(self):
        del self.available[RUNTIME_27]
        del self.devices[RUNTIME_27]
        self.assert_launch(CREATED, RUNTIME_26)

    def test_first_launch_skips_unavailable_27_with_stale_device_map(self):
        self.available[RUNTIME_27] = False
        self.assert_launch(CREATED, RUNTIME_26)

    def test_first_launch_skips_unavailable_26_with_stale_device_map(self):
        self.available[RUNTIME_26] = False
        self.assert_launch(CREATED, RUNTIME_27)

    def test_no_available_runtime_never_creates_or_boots(self):
        self.available = {RUNTIME_26: False, RUNTIME_27: False}
        self.assert_inert_failure("--headless")

    def test_missing_package_never_creates_device(self):
        self.package.unlink()
        self.assert_inert_failure("--headless")

    def test_mismatched_package_checksum_never_creates_device(self):
        self.checksum.write_text("0" * 64 + "  LocalCheckSimulator.zip\n", encoding="utf-8")
        self.assert_inert_failure("--headless")


if __name__ == "__main__":
    unittest.main()
