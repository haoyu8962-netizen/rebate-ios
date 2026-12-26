"""Offline checks on release configuration and packaged signing keys."""
from pathlib import Path
import plistlib
import shutil
import tempfile
from unittest import TestCase, main

import check


class ReleaseKeysTests(TestCase):
    def setUp(self):
        self.spec = check.setting(check.read("App/Config/Base.xcconfig"), "COULI_CONFIG_SIGN_KEYS_PROD")
        self.keys = self.spec.split()

    def test_pinned_pair_accepts_only_the_approved_production_keys(self):
        self.assertTrue(check.trusted_keys(self.spec))
        self.assertTrue(check.trusted_keys(", ".join(reversed(self.keys))))
        first, second = self.keys
        changed = first[:-1] + ("0" if first[-1] != "0" else "1")
        for sample in [None, "", [self.spec], first, first + " " + first, self.spec + " " + first,
                       changed + " " + second, self.spec.replace("prod:", "staging:", 1),
                       self.spec.replace("config-prod", "unknown"), self.spec + "00", "prod:kid:not-hex",
                       first + " " + second[:second.rindex(":") + 1] + first.split(":")[2]]:
            with self.subTest(length=len(str(sample))):
                self.assertFalse(check.trusted_keys(sample))

    def test_package_is_checked_independently_of_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            shutil.copy(check.agreements.RESOURCE, app)
            (app / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps({}))
            for spec, rejected in [(self.spec, False), (self.keys[0], True), ("", True)]:
                (app / "Info.plist").write_bytes(plistlib.dumps({"CouliConfigSignKeys": spec}))
                messages = list(check.bundle_blockers(app))
                self.assertEqual(any("验签公钥" in text for _, text in messages), rejected)


if __name__ == "__main__":
    main()
