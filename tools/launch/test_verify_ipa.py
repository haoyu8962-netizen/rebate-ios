"""离线检查发行包核对流程。不读取开发者账号、设备信息或证书。"""
from datetime import datetime, timedelta
from io import BytesIO
from pathlib import Path
import stat
import tempfile
from unittest import TestCase, main
from unittest.mock import patch
import zipfile

import verify_ipa as ipa


class DistributionTests(TestCase):
    def setUp(self):
        self.now = datetime(2026, 6, 12, 8)
        self.team = "AAAAAAAAAA"
        self.bundle = "example.couli"
        self.entitlements = {
            "application-identifier": f"{self.team}.{self.bundle}",
            "get-task-allow": False,
            "com.apple.developer.team-identifier": self.team,
            "beta-reports-active": True,
        }
        self.profile = {
            "TeamIdentifier": [self.team], "Platform": ["iOS", "visionOS"],
            "CreationDate": self.now, "ExpirationDate": self.now + timedelta(days=1),
            "Entitlements": dict(self.entitlements),
        }

    def test_distribution_profile_and_time_limits(self):
        ipa.distribution(self.entitlements, self.profile, self.team, self.bundle, self.now)
        for values in (
            {"CreationDate": self.now + timedelta(seconds=1)}, {"ExpirationDate": self.now},
            {"ProvisionsAllDevices": True}, {"ProvisionedDevices": ["demo"]}, {"ProvisionedDevices": []},
            {"TeamIdentifier": ["OTHER"]}, {"Platform": ["macOS"]}, {"Entitlements": None},
        ):
            with self.subTest(values=values), self.assertRaises(ValueError):
                ipa.distribution(self.entitlements, {**self.profile, **values}, self.team, self.bundle, self.now)

    def test_check_both_signed_and_profile_entitlements(self):
        for key, value in (
            ("get-task-allow", True), ("get-task-allow", None), ("get-task-allow", 0),
            ("beta-reports-active", False), ("application-identifier", "AAAAAAAAAA.*"),
            ("com.apple.developer.team-identifier", "Other"),
        ):
            bad = {**self.entitlements, key: value}
            with self.subTest(key=key, source="app"), self.assertRaises(ValueError):
                ipa.distribution(bad, self.profile, self.team, self.bundle, self.now)
            with self.subTest(key=key, source="profile"), self.assertRaises(ValueError):
                ipa.distribution(self.entitlements, dict(self.profile, Entitlements=bad), self.team, self.bundle, self.now)

    def test_current_device_build_only(self):
        base = ("MARKETING_VERSION = 1.2.3\nCOULI_BUILD_NUMBER = 42\nCOULI_APP_STORE_ID = 123\n"
                "PRODUCT_BUNDLE_IDENTIFIER = example.couli\n")
        info = {
            "CFBundleIdentifier": self.bundle, "CFBundleExecutable": "Couli", "CFBundleDisplayName": "凑狸",
            "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42", "CouliAppStoreID": "123",
            "MinimumOSVersion": "16.0", "UIDeviceFamily": [1], "CouliBuildConfiguration": "Release",
            "DTPlatformName": "iphoneos", "CFBundleSupportedPlatforms": ["iPhoneOS"], "DTSDKName": "iphoneos27.3",
        }
        ipa.metadata(info, base)
        for key, value in (
            ("CFBundleIdentifier", "example.else"), ("CFBundleVersion", "41"), ("CouliAppStoreID", 123),
            ("CFBundleShortVersionString", "1.2.2"), ("UIDeviceFamily", [1, 2]), ("MinimumOSVersion", "17.0"),
            ("DTPlatformName", "iphonesimulator"), ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]),
            ("DTSDKName", "iphonesimulator27.3"), ("CouliBuildConfiguration", "Staging"),
        ):
            with self.subTest(key=key), self.assertRaises(ValueError):
                ipa.metadata({**info, key: value}, base)


class PackageTests(TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def source(self, *files):
        data = BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            for name in files:
                archive.writestr(name, b"data")
        data.seek(0)
        return data

    def test_only_payload_is_extracted(self):
        exe = zipfile.ZipInfo("Payload/Couli.app/Couli")
        exe.external_attr = (stat.S_IFREG | 0o755) << 16
        source = self.source("Symbols/file", "Payload/Couli.app/Info.plist", exe)
        app = ipa.extract_app(source, self.folder)
        self.assertTrue((app / "Couli").stat().st_mode & stat.S_IXUSR)
        self.assertFalse((self.folder / "Symbols").exists())

    def test_missing_duplicate_escaped_or_special_files_fail(self):
        link = zipfile.ZipInfo("Payload/Couli.app/link")
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for file in ("Payload/Other.app/Info.plist", "Payload/Couli.app/../../else", "/absolute", link,
                     "Payload/Couli.app/./Info.plist", r"Payload\other"):
            with self.subTest(file=file), tempfile.TemporaryDirectory() as directory, self.assertRaises(ValueError):
                ipa.extract_app(self.source("Payload/Couli.app/Info.plist", file), Path(directory))
        with self.assertRaises(ValueError):
            ipa.extract_app(self.source("Symbols/file"), self.folder)

    def test_same_archive_is_used_for_digest_and_inspection(self):
        from hashlib import sha256
        path = self.folder / "Couli.ipa"
        path.write_bytes(self.source("Payload/Couli.app/Info.plist").getvalue())
        digest = sha256(path.read_bytes()).hexdigest()
        with patch.object(ipa, "inspect_app", return_value="demo") as inspect, patch("builtins.print"), \
                patch.object(ipa.check, "source_blockers", return_value=[]) as blockers:
            self.assertEqual(ipa.main([str(path), "--sha256", "0" * 64]), 2)
            inspect.assert_not_called()
            self.assertEqual(ipa.main([str(path), "--sha256", digest.upper()]), 0)
            self.assertFalse(inspect.call_args.args[0].exists())
            blockers.return_value = [("法务", "待定")]
            self.assertEqual(ipa.main([str(path)]), 1)
            inspect.side_effect = ValueError("签名核对失败")
            self.assertEqual(ipa.main([str(path)]), 2)

    def test_unreadable_or_corrupt_package_cannot_be_reported_as_success(self):
        path = self.folder / "Couli.ipa"
        with patch("builtins.print"):
            self.assertEqual(ipa.main([str(path)]), 2)
            path.write_bytes(b"file")
            self.assertEqual(ipa.main([str(path)]), 2)


if __name__ == "__main__":
    main()
