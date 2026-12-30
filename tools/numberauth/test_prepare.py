"""Preparation and failure paths, no vendor archive required."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import prepare


class NumberAuthPreparationTests(unittest.TestCase):
    def setUp(self):
        self.spec = {"targets": {"Couli": {
            "sources": [], "dependencies": [],
            "settings": {"base": {}, "configs": {
                "Staging": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG STAGING"},
                "Release": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": ""},
                "Debug": {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG"},
            }},
        }}}

    def test_real_static_sdk_only_for_unsigned_staging(self):
        app = prepare.configure(self.spec)["targets"]["Couli"]
        self.assertFalse(app["settings"]["base"]["CODE_SIGNING_ALLOWED"])
        self.assertEqual([f["framework"] for f in app["dependencies"]],
                         ["LocalSDK/" + name + ".xcframework" for name in prepare.LIBS])
        self.assertTrue(all(f["embed"] is False for f in app["dependencies"]))
        for key, cfg in app["settings"]["configs"].items():
            self.assertEqual("COULI_CARRIER_LINK" in cfg["SWIFT_ACTIVE_COMPILATION_CONDITIONS"], key == "Staging")

    def test_logic_tests_never_link_or_copy_vendor(self):
        app = prepare.configure(self.spec, with_tests=True)["targets"]["Couli"]
        self.assertEqual(app["dependencies"], [])
        self.assertEqual(app["sources"], [{"path": "LocalSDK/Native"}])
        self.assertNotIn("COULI_CARRIER_LINK", str(app))

    def test_mismatched_archive_stops_before_extraction(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.zip"
            path.write_bytes(b"fixture")
            dest = Path(tmp) / "out"
            with self.assertRaisesRegex(ValueError, "原包"):
                prepare.extract(path, dest)
            self.assertFalse(dest.exists())

    def test_no_write_to_another_repository_or_existing_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / ".git").mkdir()
            with self.assertRaisesRegex(ValueError, "Git"):
                prepare.prepare(None, path / "out", with_tests=True)
            self.assertFalse((path / "out").exists())
            with self.assertRaisesRegex(ValueError, "不存在"):
                prepare.prepare(None, path, with_tests=True)

    def test_no_local_output_inside_project(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(prepare, "ROOT", Path(tmp)):
            with self.assertRaisesRegex(ValueError, "仓库外"):
                prepare.prepare(None, Path(tmp) / "out")
            self.assertFalse((Path(tmp) / "out").exists())


if __name__ == "__main__":
    unittest.main()
