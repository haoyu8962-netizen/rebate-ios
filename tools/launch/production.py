#!/usr/bin/env python3
"""Build the production search snapshot and compare a release to live public configuration.

--sync writes only the validated search switches for the current app version and build.
--verify compares switches and the four published agreements without writing anything.
Neither operation follows redirects or uses account credentials.
"""
import argparse
import json
import os
from pathlib import Path
import re
import sys
import tempfile

import agreements

ROOT = Path(__file__).resolve().parents[2]
RESOURCE = ROOT / "App/Resources/ReleaseSearch.json"
MAX_BYTES = 16384
PLATFORMS = set(json.loads((ROOT / "contracts/snapshot/contracts/enums/platform.json").read_bytes())
                ["enums"]["platform"]["values"])


def identity():
    base = (ROOT / "App/Config/Base.xcconfig").read_text(encoding="utf-8")
    def setting(name):
        match = re.search(rf"^{name}[ \t]*=[ \t]*([\d.]+)[ \t]*$", base, re.MULTILINE)
        agreements.require(match, f"未找到 {name}")
        return match[1]
    return {"format": 1, "source": "production", "appVersion": setting("MARKETING_VERSION"),
            "build": setting("COULI_BUILD_NUMBER")}


def validate(data):
    base = identity()
    agreements.require(isinstance(data, dict) and set(data) == set(base) | {"searchStatus"}
                       and type(data["format"]) is int and all(data[k] == v for k, v in base.items()),
                       "搜索配置环境、App 版本或构建号不符")
    status = data["searchStatus"]
    agreements.require(isinstance(status, dict) and status and set(status).issubset(PLATFORMS)
                       and all(item in ("on", "off") for item in status.values()), "搜索配置格式不符")
    return data


def build(config):
    agreements.require(isinstance(config, dict) and config.get("h5_base_url") in
                       ("https://h5.couliapp.com", "https://h5.couliapp.com/"), "配置未指向正式 H5 服务")
    features = config.get("features")
    agreements.require(isinstance(features, dict), "没有生产平台配置")
    return validate({**identity(), "searchStatus": features.get("search_status")})


def read(path):
    data = path.read_bytes()
    agreements.require(len(data) <= MAX_BYTES, "搜索配置文件过大")
    return validate(json.loads(data))


def sync(destination=RESOURCE, fetch=agreements.public_read):
    result = build(fetch("/v1/config"))
    data = (json.dumps(result, sort_keys=True, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    agreements.require(len(data) <= MAX_BYTES, "搜索配置文件过大")
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as tmp:
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            tmp.close()
            os.replace(tmp.name, destination)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
    return result


def compare(config, live, snapshot, bundle):
    agreements.require(build(config) == validate(snapshot), "包内平台搜索选项与生产不一致")
    agreements.require(agreements.verify(bundle) == "published", "包内仍是审阅稿")
    agreements.require(live == bundle, "包内协议版本、清单或正文与线上不一致")
    legal = config.get("legal")
    agreements.require(isinstance(legal, dict), "生产服务未提供协议版本")
    for document in live["documents"]:
        kind = document["type"]
        if kind not in ("privacy", "agreement"):
            continue
        version = legal.get(kind)
        agreements.require(isinstance(version, dict) and agreements.positive(version.get("version"))
                           and version["version"] == document["version"], f"{kind} 的配置与现行正文版本不符")
    privacy = legal["privacy"]
    agreements.require(agreements.positive(privacy.get("min_version"))
                       and privacy["min_version"] <= privacy["version"], "隐私政策最低版本不符")


def verify(fetch=agreements.public_read, snapshot_path=RESOURCE, bundle_path=agreements.RESOURCE):
    config = fetch("/v1/config")
    build(config)
    live = agreements.build(fetch)
    compare(config, live, read(snapshot_path), json.loads(bundle_path.read_bytes()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--sync", action="store_true", help="从正式服务导出当前版本的平台搜索开关")
    mode.add_argument("--verify", action="store_true", help="在线核对正式配置及当前四份协议")
    try:
        if parser.parse_args().sync:
            sync()
            print("生产搜索配置已更新。请重新生成工程并打包。")
        else:
            verify()
            print("已在线核对生产搜索配置和四份现行协议。")
    except (OSError, ValueError, KeyError, TypeError, RecursionError) as error:
        print(f"生产配置校验失败。{error}", file=sys.stderr)
        sys.exit(1)
