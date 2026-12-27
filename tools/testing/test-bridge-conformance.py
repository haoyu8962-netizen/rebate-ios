import http.client
import importlib.util
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("bridge", Path(__file__).with_name("bridge-conformance.py"))
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class LocalConformanceServer(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.assets = self.root / "assets"
        self.assets.mkdir()
        self.index = self.root / "index.html"
        self.index.write_text('<script src="/assets/main.js"></script><link href="./assets/app.css">')
        (self.assets / "main.js").write_bytes(b"run()")
        (self.assets / "app.css").write_bytes(b"html {}")

    def test_maps_vite_asset_roots_and_query_without_exposing_project(self):
        routes = bridge.load_dist(self.root)
        server = bridge.ThreadingHTTPServer((bridge.HOST, 0), bridge.handler(routes))
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        for url, content in [
            ("/conformance/?frame=child", self.index.read_bytes()),
            ("/conformance/?cases=app.getEnv/normal", self.index.read_bytes()),
            ("/assets/main.js", b"run()"),
            ("/conformance/assets/app.css?v=1", b"html {}"),
            ("/", None),
        ]:
            with self.subTest(url=url):
                conn = http.client.HTTPConnection(bridge.HOST, server.server_port, timeout=3)
                self.addCleanup(conn.close)
                conn.request("GET", url)
                response = conn.getresponse()
                self.assertEqual(response.status, 200 if content is not None else 404)
                if content is not None:
                    self.assertEqual(response.getheader("Cache-Control"), "no-store")
                    self.assertEqual(response.read(), content)

    def test_rejects_missing_script_and_external_asset_before_launch(self):
        for src in ["/assets/absent.js", "https://example.invalid/assets/main.js", "./assets/app.css"]:
            with self.subTest(src=src), self.assertRaises(ValueError):
                self.index.write_text(f'<script src="{src}"></script>')
                bridge.load_dist(self.root)

    def test_reference_to_symlink_not_served(self):
        (self.assets / "export.js").symlink_to(self.assets / "main.js")
        self.index.write_text('<script src="/assets/export.js"></script>')
        with self.assertRaises(ValueError):
            bridge.load_dist(self.root)

    def test_child_receives_switch_and_failure_code_propagates(self):
        with patch.object(bridge, "PORT", 0), patch.object(bridge.subprocess, "call", return_value=17) as launch:
            self.assertEqual(bridge.run(self.root, ["xcodebuild", "test"]), 17)
            self.assertEqual(launch.call_args[0][0], ["xcodebuild", "test"])
            self.assertEqual(launch.call_args[1]["env"]["TEST_RUNNER_COULI_CONFORMANCE"], "1")


if __name__ == "__main__":
    unittest.main()
