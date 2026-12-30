import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock
import zipfile

import prepare


def sample():
    return {
        "inbound": [
            {"kind": "custom_scheme", "platforms": ["ios"], "scheme": "tbopen123", "source_sdk": "baichuan"},
        ],
        "sdk_queries": [{"ios_scheme": key, "source_sdk": "baichuan"}
                        for key in ("taobaolite", "tmall", "tbopen")],
    }


class StageChecks(unittest.TestCase):
    def test_client_scheme_is_not_an_affiliate_key_or_an_app_query(self):
        registry = sample()
        self.assertTrue(prepare.registered(registry, "tbopen123"))
        self.assertFalse(prepare.registered(registry, "tbopen456"))
        for key, wrong in [("platforms", ["android"]), ("kind", "universal_link"), ("source_sdk", "other")]:
            data = sample()
            data["inbound"][0][key] = wrong
            self.assertFalse(prepare.registered(data, "tbopen123"))
        data = sample()
        data["sdk_queries"][0]["source_sdk"] = "other"
        self.assertFalse(prepare.registered(data, "tbopen123"))
        data = sample()
        data["inbound"] *= 2
        self.assertFalse(prepare.registered(data, "tbopen123"))

    def test_local_edits_cannot_enable_a_device_build(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            filename = "contracts/apps.json"
            path = root / "contracts/snapshot" / filename
            path.parent.mkdir(parents=True)
            path.write_text("{}", encoding="utf-8")
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            (root / "contract.lock").write_text(json.dumps({"files": {filename: digest}}), encoding="utf-8")
            self.assertEqual(prepare.locked_apps(root), {})
            path.write_text(json.dumps(sample()), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "校验值"):
                prepare.locked_apps(root)

    def test_extra_or_duplicate_query_requires_review(self):
        for scheme in ["tbopen", "other"]:
            data = sample()
            data["sdk_queries"].append({"source_sdk": "baichuan", "ios_scheme": scheme})
            self.assertFalse(prepare.registered(data, "tbopen123"))

    def test_interactive_build_stops_before_copying_vendor_material(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            output = path / "out"
            with mock.patch.object(prepare, "verify_vendor", return_value="tbopen123"), \
                    mock.patch.object(prepare, "registered", return_value=False):
                with self.assertRaisesRegex(ValueError, "锁定契约"):
                    prepare.prepare(path, path, output, device=True)
            self.assertFalse(output.exists())

    def test_unregistered_or_obsolete_artifact_is_never_selected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            (path / prepare.ARCHIVE).write_bytes(b"sample")
            (path / prepare.V6_FILE).write_bytes(b"v6")
            manifest = path / "MANIFEST.sha256"
            current = hashlib.sha256(b"v6").hexdigest() + "  " + prepare.V6_FILE
            manifest.write_text(current + "  AppKey 123 V6\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "SDK"):
                prepare.verify_vendor(path)
            with mock.patch.object(prepare, "ARCHIVE_DIGEST", hashlib.sha256(b"sample").hexdigest()):
                self.assertEqual(prepare.verify_vendor(path), "tbopen123")
                manifest.write_text(current + "  AppKey 123 V5\n", encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "V6"):
                    prepare.verify_vendor(path)
                (path / prepare.V6_FILE).write_bytes(b"old")
                with self.assertRaisesRegex(ValueError, "图片"):
                    prepare.verify_vendor(path)

    def test_staging_only_callback_and_no_relaxation_of_transport_policy(self):
        source = (prepare.ROOT / "App/Info.plist").read_text()
        modified = prepare.register_return(source, "tbopen123", sample())
        for name in ["tbopen123://", "tbopen", "tbopen1<xml>", "couli"]:
            with self.assertRaises(ValueError):
                prepare.register_return(source, name, sample())
        for debug in (1, 0):
            text = subprocess.check_output([
                "xcrun", "clang", "-E", "-P", "-x", "c", "-DCOULI_DEBUG_DEEPLINK=" + str(debug), "-"
            ], input=modified.encode())
            info = plistlib.loads(text)
            schemes = [item for kind in info["CFBundleURLTypes"] for item in kind["CFBundleURLSchemes"]]
            self.assertEqual(schemes, ["couli-debug", "tbopen123"] if debug else ["couli"])
            self.assertEqual(set(info.get("LSApplicationQueriesSchemes", [])), prepare.QUERIES if debug else set())
            self.assertNotIn("NSAppTransportSecurity", info)

    def test_prepare_never_writes_into_a_worktree_or_nonempty_folder(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            output = path / "out"
            for target in [path, prepare.ROOT / "not-a-build"]:
                with self.assertRaisesRegex(ValueError, "隔离"):
                    prepare.prepare(path, path, target)
            (path / ".git").mkdir()
            with self.assertRaisesRegex(ValueError, "Git"):
                prepare.prepare(path, path, output)

    def test_unexpected_paths_fail_before_any_files_are_extracted(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            archive = path / "fixture.zip"
            with zipfile.ZipFile(archive, "w") as fixture:
                fixture.writestr("sdk/Source/bundle/SmartLink.bundle/../../../other", "invalid")
            with self.assertRaisesRegex(ValueError, "无效路径"):
                prepare.unpack(archive, path / "vendor")
            self.assertFalse((path / "other").exists())

    def test_only_staging_has_compiler_flags(self):
        configurations = {"Debug": {}, "Release": {}, "Staging": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG STAGING"}}
        target = {"dependencies": [], "sources": [], "settings": {"configs": configurations}}
        prepare.configure_spec({"targets": {"Couli": target}, "packages": {}}, False)
        self.assertEqual(configurations["Release"], {})
        self.assertEqual(configurations["Debug"], {})
        self.assertFalse(configurations["Staging"]["CODE_SIGNING_ALLOWED"])
        self.assertEqual(configurations["Staging"]["SUPPORTED_PLATFORMS"], "iphoneos")
        # AlibcTradeContainer and AlibcTradeUltimateBizSDK both reference TKCpsManage + munion.
        self.assertIn("-framework MunionBcAdSDK", configurations["Staging"]["OTHER_LDFLAGS"])
        self.assertNotIn("-framework AdSupport", configurations["Staging"]["OTHER_LDFLAGS"])
        self.assertNotIn("Triver", configurations["Staging"]["OTHER_LDFLAGS"])


if __name__ == "__main__":
    unittest.main()
