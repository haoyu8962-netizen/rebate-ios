"""Assembly and resource checks only. No vendor archive needed."""
from copy import deepcopy
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import prepare


class AssemblyTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.spec = {"targets": {"Couli": {
            "sources": [], "settings": {"base": {}, "configs": {
                "Release": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "RELEASE"},
                "Staging": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG STAGING"},
            }}, "dependencies": [],
        }}}

    def test_link_is_unsigned_and_release_never_receives_the_compilation_condition(self):
        original = deepcopy(self.spec)
        target = prepare.configure(self.spec, True)["targets"]["Couli"]
        self.assertFalse(target["settings"]["base"]["CODE_SIGNING_ALLOWED"])
        self.assertEqual(target["settings"]["configs"]["Release"],
                         original["targets"]["Couli"]["settings"]["configs"]["Release"])
        self.assertIn("COULI_PUSH_LINK", target["settings"]["configs"]["Staging"]["SWIFT_ACTIVE_COMPILATION_CONDITIONS"])
        self.assertEqual(target["dependencies"], [{"framework": "LocalSDK/" + name + ".xcframework", "embed": False}
                                                   for name in prepare.PINS])
        self.assertEqual(len(target["dependencies"]), 3)
        self.assertNotIn("ServiceExtension", str(target))

    def test_tests_do_not_load_the_vendor(self):
        result = prepare.configure(self.spec, False)["targets"]["Couli"]
        self.assertEqual(result["dependencies"], [])
        self.assertEqual(result["sources"], [{"path": "LocalSDK/Native"}])
        self.assertNotIn("COULI_PUSH_LINK", str(result))

    def test_existing_or_versioned_destination_is_refused(self):
        with self.assertRaises(ValueError):
            prepare.prepare(None, self.root)
        (self.root / ".git").mkdir()
        with self.assertRaises(ValueError):
            prepare.prepare(None, self.root / "copy")
        self.assertFalse((self.root / "copy").exists())

    def test_wiring_must_match_once(self):
        destination = self.root / "App/Sources/Privacy"
        destination.mkdir(parents=True)
        file = destination / "PrivacyController.swift"
        file.write_text("        pushStart: @escaping\n" * 2)
        with self.assertRaises(ValueError):
            prepare.wire(self.root, True)

    def test_dependency_drift_copies_nothing(self):
        for filename, _ in prepare.PINS.values():
            (self.root / filename).write_bytes(b"changed")
        with self.assertRaises(ValueError):
            prepare.extract(self.root, self.root / "LocalSDK")
        self.assertFalse((self.root / "LocalSDK").exists())

    def test_only_main_framework_and_resources_are_copied(self):
        path = self.root / "fixture.zip"
        with zipfile.ZipFile(path, "w") as output:
            output.writestr("MobPush/MobPush.bundle/test.png", b"data")
            output.writestr("MobPush/MobPush.xcframework/Info.plist", b"data")
            output.writestr("MobPush/MobPushServiceExtension.xcframework/Info.plist", b"extension")
            output.writestr("MobPush/Demo/Info.plist", b"sample")
        pins = {"MobPush": (path.name, hashlib.sha256(path.read_bytes()).hexdigest())}
        directory = self.root / "result"
        with patch.object(prepare, "PINS", pins):
            prepare.extract(self.root, directory)
        self.assertEqual({p.relative_to(directory).as_posix() for p in directory.rglob("*") if p.is_file()},
                         {"Resources/MobPush.bundle/test.png", "MobPush.xcframework/Info.plist"})

    def test_native_gate_uses_one_entry_and_no_direct_settings_request(self):
        files = list((prepare.SDK / "native").glob("*.swift"))
        combined = "\n".join(f.read_text() for f in files)
        self.assertNotIn(".requestAuthorization(", combined)
        self.assertEqual(combined.count("MobPush.setupNotification("), 1)
        self.assertIn("MobPush.setupNotification(", (prepare.SDK / "native/PrivacyGate.swift").read_text())
        self.assertIn("MobPush.setAutomaticHandleNotification(false)", combined)
        self.assertIn("MobPush.stopScene()", combined)
        self.assertIn("MobPush.setAPNsForProduction(false)", combined)
        self.assertIn("appSecret: nil", combined)
        for source in files:
            self.assertIn("#if !COULI_PUSH_LINK || !STAGING || !DEBUG", source.read_text())

    def test_renewal_hook_exists_only_in_generated_workspaces(self):
        gate_path = "Packages/Core/Sources/Privacy/PrivacyGate.swift"
        inputs = [gate_path] + ["App/Sources/" + name + ".swift" for name in (
            "Privacy/PrivacyController", "CouliApp", "ClientCore/AppPermissions", "Me/AppMe")]
        before = {path: (prepare.ROOT / path).read_bytes() for path in inputs}
        original = before[gate_path].decode("utf-8")

        # 正式工程不带钩子，且与隐私守卫钉住的基准逐字节一致。
        production = list((prepare.ROOT / "App/Sources").rglob("*.swift"))
        for folder in prepare.ROOT.glob("Packages/*/Sources"):
            production.extend(folder.rglob("*.swift"))
        self.assertIn(prepare.ROOT / gate_path, production)
        self.assertEqual([path.relative_to(prepare.ROOT).as_posix() for path in production
                          if "onRenewalDeclined" in path.read_text(encoding="utf-8")], [])
        guard = (prepare.ROOT / "AppTests/PrivacyVisualGuardTests.swift").read_text(encoding="utf-8")
        marker = '"' + gate_path + '":'
        self.assertEqual(guard.count(marker), 1)
        pinned = guard.split(marker, 1)[1].split('"')[1]
        self.assertEqual(hashlib.sha256(before[gate_path]).hexdigest(), pinned)

        # 隔离工程的推送来源仍要靠这个钩子断开。
        shared = (prepare.SDK / "shared/StagedPushSource.swift").read_text(encoding="utf-8")
        self.assertEqual(shared.count("gate.onRenewalDeclined = "), 1)

        def code(text):
            return [line for line in text.splitlines() if line.strip() and not line.strip().startswith("//")]

        def body(text):
            start = "    public func declinedRenewal() {\n"
            self.assertEqual(text.count(start), 1)
            return code(text.split(start, 1)[1].split("\n    }\n", 1)[0])

        declaration = "    public var onRenewalDeclined:"
        call = "        onRenewalDeclined?()"
        for linked in (False, True):
            with self.subTest(linked=linked):
                output = self.root / ("linked" if linked else "logic")
                for path in inputs:
                    prepare.copy_file(prepare.ROOT / path, output / path)
                prepare.wire(output, linked)

                generated = (output / gate_path).read_text(encoding="utf-8")
                everything = "\n".join(path.read_text(encoding="utf-8") for path in output.rglob("*.swift"))
                self.assertEqual(everything.count("var onRenewalDeclined"), 1)
                self.assertEqual(everything.count("onRenewalDeclined?()"), 1)

                lines = code(generated)
                declared = [line for line in lines if line.startswith(declaration)]
                self.assertEqual(len(declared), 1)
                self.assertEqual(lines.count(call), 1)
                self.assertLess(lines.index("public final class PrivacyGate {"), lines.index(declared[0]))
                self.assertLess(lines.index(declared[0]), lines.index("    public init(", lines.index(
                    "public final class PrivacyGate {")))

                # 调用直接写在函数体这一层，在进入基本模式之后同步执行，不包任务或条件。
                declined = body(generated)
                self.assertEqual(declined.count(call), 1)
                self.assertEqual(declined.count("        enterBasicMode()"), 1)
                self.assertLess(declined.index("        enterBasicMode()"), declined.index(call))
                self.assertEqual([line for line in declined if line != call], body(original))

                # 除声明和调用外，闸门代码没有别的变化。
                self.assertEqual([line for line in lines if line != call and line != declared[0]], code(original))
                self.assertEqual({path: (prepare.ROOT / path).read_bytes() for path in inputs}, before)

    def test_renewal_hook_refuses_drifted_gate_anchors(self):
        gate_path = "Packages/Core/Sources/Privacy/PrivacyGate.swift"
        inputs = [gate_path] + ["App/Sources/" + name + ".swift" for name in (
            "Privacy/PrivacyController", "CouliApp", "ClientCore/AppPermissions", "Me/AppMe")]
        before = {path: (prepare.ROOT / path).read_bytes() for path in inputs}
        original = before[gate_path].decode("utf-8")

        for linked in (False, True):
            mode = "linked" if linked else "logic"
            output = self.root / mode / "expected"
            for path in inputs:
                prepare.copy_file(prepare.ROOT / path, output / path)
            prepare.wire(output, linked)
            generated = (output / gate_path).read_text(encoding="utf-8")
            self.assertNotEqual(generated, original, "隔离工程没有接入拒绝新版的回调")

            # 从实际生成结果找出两处插入点，去掉紧邻的原文，不限定实现选用哪一行作锚点。
            old, new = original.split("\n"), generated.split("\n")
            first = 0
            while first < len(old) and old[first] == new[first]:
                first += 1
            tail = 0
            while tail < len(old) and old[-1 - tail] == new[-1 - tail]:
                tail += 1
            last = len(old) - tail
            self.assertGreater(first, 0)
            self.assertGreater(last, first, "声明和调用必须是两处独立接线")
            self.assertLess(last, len(old))

            drifts = {
                "declaration-missing": "\n".join(old[:first - 1] + old[first + 1:]),
                "call-missing": "\n".join(old[:last - 1] + old[last + 1:]),
                "ambiguous": original + "\n" + original,
            }
            for name, text in drifts.items():
                with self.subTest(linked=linked, drift=name):
                    drifted = self.root / mode / name
                    for path in inputs:
                        prepare.copy_file(prepare.ROOT / path, drifted / path)
                    (drifted / gate_path).write_text(text, encoding="utf-8")
                    with self.assertRaises(ValueError):
                        prepare.wire(drifted, linked)
        self.assertEqual({path: (prepare.ROOT / path).read_bytes() for path in inputs}, before)


if __name__ == "__main__":
    unittest.main()
