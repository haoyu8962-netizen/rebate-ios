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


if __name__ == "__main__":
    unittest.main()
