"""分发清单中内容、文件名或长度不匹配时必须阻止换锁。"""
import hashlib
import json
from pathlib import Path
import runpy
import unittest

verify = runpy.run_path(str(Path(__file__).with_name("client_vectors.py")))["verify"]
RAW = b'{"label": "sample"}\n'
NAME = "nested/test-vectors.json"


def manifest(name=NAME, raw=RAW, **override):
    item = dict(bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())
    item.update(override)
    return json.dumps(dict(format="couli-client-vectors-manifest/1", algorithm="sha256", files={name: item}))


class SharedVectors(unittest.TestCase):
    def test_exact_bytes_including_whitespace(self):
        verify(manifest(), {NAME: RAW})
        for changed in (RAW.rstrip(), RAW.replace(b" ", b"\t"), RAW + b"\n", RAW.replace(b"sample", b"SAMPLE")):
            with self.subTest(changed=changed), self.assertRaisesRegex(ValueError, "摘要"):
                verify(manifest(), {NAME: changed})

    def test_invalid_entry_and_manifest(self):
        for invalid in (manifest(bytes=0), manifest(bytes=True), manifest(sha256=None),
                        manifest().replace("sha256", "sha512"), manifest().replace("/1", "/2"),
                        '{"files": {}, "files": {}}', '[]', '{}'):
            with self.subTest(manifest=invalid), self.assertRaises(ValueError):
                verify(invalid, {NAME: RAW})

    def test_missing_extra_and_malformed_cases(self):
        for actual in ({}, {NAME: RAW, "extra.json": RAW}, {"renamed.json": RAW}):
            with self.subTest(actual=actual), self.assertRaises(ValueError):
                verify(manifest(), actual)
        for bad in (b"[", b'{"x":1,"x":2}'):
            with self.assertRaises(ValueError):
                verify(manifest(raw=bad), {NAME: bad})

    def test_no_parent_path_or_absolute_filename(self):
        for name in ("../file", "/file", "specs/../../file", r"specs\file", "./file", "a//file"):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "路径"):
                verify(manifest(name=name), {name: RAW})


if __name__ == "__main__":
    unittest.main()
