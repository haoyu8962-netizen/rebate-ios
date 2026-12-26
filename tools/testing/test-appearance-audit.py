import json
from pathlib import Path
import runpy
import tempfile
import unittest

audit = runpy.run_path(str(Path(__file__).with_name("appearance-audit.py")))


class CollectAppearanceTests(unittest.TestCase):
    def test_export_uses_scene_time_not_manifest_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            captures = []
            for label, stamp in (("scene-Second", 3), ("scene-First", 1), ("App Screenshot", 2),
                                 ("Element Screenshot", 2), ("App Screenshot", 2.5), ("Element Screenshot", 2.5)):
                filename = str(len(captures)) + ".png"
                (root / filename).write_bytes(b"\x89PNG\r\n\x1a\n" + filename.encode())
                captures.append({"suggestedHumanReadableName": label + "_" + filename,
                                 "timestamp": stamp, "exportedFileName": filename})
            manifest = [{"testIdentifier": "RouteAppearanceTests/testExample()", "attachments": captures}]
            (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            observed = audit["collect"](root, root)
            self.assertEqual(observed, {"First": 2, "Second": 0})
            self.assertEqual((root / "FirstElement2.png").read_bytes(), (root / "5.png").read_bytes())
            with self.assertRaises(ValueError):
                audit["copy_png"]({"exportedFileName": "../source.png"}, root, root / "unsafe.png")

    def test_both_contrast_failures_count(self):
        count = audit["counts_from_log"]
        lines = ["Added attachment named 'scene-MyPage'", " : Contrast nearly passed", " : Contrast failed"]
        self.assertEqual(count(lines), {"MyPage": 2})
        with self.assertRaises(ValueError):
            count(lines + [lines[0]])
        with self.assertRaises(ValueError):
            count(lines + ["Test Case 'X' started", " : Contrast failed"])

    def test_every_available_route_has_a_test_or_explicit_disposition(self):
        scenes = audit["expected_scenes"]()
        routes = json.loads(audit["CONTRACT"].read_text(encoding="utf-8"))["routes"]
        status = audit["route_coverage"](routes, scenes)
        self.assertNotIn("missing", status.values())
        self.assertEqual(status["InviteLink"], "dispatch")
        self.assertEqual(status["Agreement"], "web-unverified")
        self.assertEqual(status["HomePreview"], "debug-only")
        scenes.remove("Home")
        self.assertEqual(audit["route_coverage"](routes, scenes)["Home"], "missing")


if __name__ == "__main__":
    unittest.main()
