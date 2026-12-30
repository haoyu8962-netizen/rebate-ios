#!/usr/bin/env python3
"""用本机 Vite 产物运行 iOS 桥一致性测试。用法见 docs/dev-notes.md。"""
from argparse import ArgumentParser, REMAINDER
from html.parser import HTMLParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import subprocess
import sys
from threading import Thread
from urllib.parse import urljoin, urlsplit

HOST = "127.0.0.1"
PORT = 8789
ROOT = "/conformance/"
TYPES = {
    ".js": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".png": "image/png",
    ".svg": "image/svg+xml",
    ".woff2": "font/woff2",
}


class EntryReferences(HTMLParser):
    def __init__(self):
        super().__init__()
        self.entries = []

    def handle_starttag(self, tag, attrs):
        data = dict(attrs)
        ref = data.get("src") if tag == "script" else data.get("href") if tag == "link" else None
        if ref:
            self.entries.append(urlsplit(urljoin(ROOT, ref)))


def load_dist(folder):
    """只发布构建出的入口和静态资源。兼容 /assets/ 与 /conformance/assets/ 两种 base。"""
    html = folder / "index.html"
    assets = folder / "assets"
    if html.is_symlink() or assets.is_symlink() or not html.is_file() or not assets.is_dir():
        raise ValueError("需要 conformance 构建目录下的 index.html 和 assets")
    routes = {ROOT: ("text/html; charset=utf-8", html.read_bytes())}
    for path in assets.iterdir():
        if path.suffix not in TYPES or path.is_symlink() or not path.is_file():
            continue
        content = (TYPES[path.suffix], path.read_bytes())
        for base in ("/assets/", ROOT + "assets/"):
            routes[base + path.name] = content
    refs = EntryReferences()
    refs.feed(routes[ROOT][1].decode("utf-8"))
    if not any(ref.path.endswith(".js") for ref in refs.entries):
        raise ValueError("一致性入口缺少脚本")
    for ref in refs.entries:
        if ref.scheme or ref.netloc or ref.path not in routes or not routes[ref.path][1]:
            raise ValueError("入口引用了外部或缺失的资源，请检查 conformance 构建产物")
    return routes


def handler(routes):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            key = urlsplit(self.path).path
            if self.headers.get("Host") != f"{HOST}:{self.server.server_port}" or key not in routes:
                self.send_error(404)
                return
            mime, data = routes[key]
            self.send_response(200)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass

    return Handler


def run(folder, command):
    routes = load_dist(folder)
    with ThreadingHTTPServer((HOST, PORT), handler(routes)) as server:
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            env = dict(os.environ, TEST_RUNNER_COULI_CONFORMANCE="1")
            return subprocess.call(command, env=env)
        finally:
            server.shutdown()
            thread.join()


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("dist", type=Path, help="apps/h5/dist/web/conformance")
    parser.add_argument("command", nargs=REMAINDER, help="xcodebuild test 及其参数")
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("需要指定测试命令")
    try:
        return run(args.dist, command)
    except (OSError, ValueError) as error:
        print(f"一致性测试未能启动，{error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
