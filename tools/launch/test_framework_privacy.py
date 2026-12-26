"""Offline verification for bundled animation framework and disclosure."""
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest

import check


class FrameworkTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name)
        self.library = self.app / "Frameworks/Lottie.framework"
        self.library.mkdir(parents=True)
        self.notice = self.app / "Lottie-LICENSE.txt"
        shutil.copy(check.ROOT / "App/Resources/Notices" / self.notice.name, self.notice)
        self.binary = self.library / "Lottie"
        self.binary.write_bytes(b"example")
        self.info = self.library / "Info.plist"
        self.identity = {"CFBundleIdentifier": "com.airbnb.Lottie", "CFBundleShortVersionString": "4.6.1"}
        self.info.write_bytes(plistlib.dumps(self.identity))
        self.sdk = self.library / "PrivacyInfo.xcprivacy"
        self.sdk.write_bytes(plistlib.dumps(check.LOTTIE_PRIVACY))
        (self.app / "PrivacyInfo.xcprivacy").write_bytes((check.ROOT / "App/Resources/PrivacyInfo.xcprivacy").read_bytes())

    def blockers(self):
        return list(check.framework_blockers(self.app))

    def test_reviewed_source_and_binary_plists(self):
        self.assertEqual([], self.blockers())
        self.sdk.write_bytes(plistlib.dumps(check.LOTTIE_PRIVACY, fmt=plistlib.FMT_BINARY))
        self.assertEqual([], self.blockers())
        self.assertEqual([], list(check.privacy_blockers(self.app)))

    def test_version_identifier_and_contents(self):
        for key in self.identity:
            with self.subTest(key=key):
                self.info.write_bytes(plistlib.dumps({**self.identity, key: "unreviewed"}))
                self.assertTrue(self.blockers())
        self.info.write_bytes(plistlib.dumps(self.identity))
        for file in (self.info, self.binary, self.notice, self.sdk):
            with self.subTest(file=file.name):
                good = file.read_bytes()
                file.write_bytes(b"")
                self.assertTrue(self.blockers())
                file.unlink()
                self.assertTrue(self.blockers())
                file.write_bytes(good)
                self.assertEqual([], self.blockers())

    def test_tracking_collection_purposes_and_unreviewed_manifests(self):
        for change in (
                {"NSPrivacyTracking": True}, {"NSPrivacyTracking": 0},
                {"NSPrivacyTrackingDomains": ["example.invalid"]},
                {"NSPrivacyCollectedDataTypes": [{"NSPrivacyCollectedDataType": "email"}]},
                {"NSPrivacyAccessedAPITypes": []}, {"extra": []}):
            with self.subTest(change=change):
                self.sdk.write_bytes(plistlib.dumps({**check.LOTTIE_PRIVACY, **change}))
                self.assertTrue(self.blockers())
        self.sdk.write_bytes(plistlib.dumps(check.LOTTIE_PRIVACY))
        self.assertEqual([], self.blockers())
        extra = self.app / "More.bundle"
        extra.mkdir()
        (extra / self.sdk.name).write_bytes(self.sdk.read_bytes())
        self.assertTrue(self.blockers())
        shutil.rmtree(extra)
        (self.library.parent / "More.framework").mkdir()
        self.assertTrue(self.blockers())


if __name__ == "__main__":
    unittest.main()
