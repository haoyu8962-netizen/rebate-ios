"""DSX-140 从锁定提交核验分发清单，逐字节保留 specs/client 的 JSON 文件。"""
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


def unique(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError(f"清单键重复 {key}")
        result[key] = value
    return result


def verify(manifest, files):
    data = json.loads(manifest, object_pairs_hook=unique)
    if (not isinstance(data, dict) or data.get("format") != "couli-client-vectors-manifest/1"
            or data.get("algorithm") != "sha256" or not isinstance(data.get("files"), dict)):
        raise ValueError("不支持的共享样例清单")
    expected = data["files"]
    if not files or expected.keys() != files.keys():
        raise ValueError(f"清单与目录不符 {sorted(expected.keys() ^ files.keys())}")
    for name, raw in files.items():
        if not all(re.fullmatch(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", part) for part in name.split("/")):
            raise ValueError(f"路径无效 {name}")
        info = expected[name]
        if (not isinstance(info, dict) or type(info.get("bytes")) is not int or info["bytes"] != len(raw)
                or info.get("sha256") != hashlib.sha256(raw).hexdigest()):
            raise ValueError(f"长度或摘要不一致 {name}")
        json.loads(raw, object_pairs_hook=unique)


def snapshot(repo, commit, output):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("提交号格式错误")

    def git(*args):
        return subprocess.check_output(["git", "-C", repo, *args])

    # 只读提交里的普通文件。文件名来自 Git 目录树，不用清单的字符串拼文件系统路径。
    files = {}
    for line in git("ls-tree", "-rz", f"{commit}:specs/client").split(b"\0"):
        if not line:
            continue
        meta, name = line.decode("utf-8").split("\t", 1)
        mode, kind, blob = meta.split()
        if mode != "100644" or kind != "blob":
            raise ValueError(f"共享样例应为普通文件 {name}")
        if name != "README.md":
            files[name] = git("cat-file", "blob", blob)
    verify(files.pop("manifest.json", b"{}"), files)
    for name, raw in files.items():
        dest = output / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(raw)
    print(f"specs/client 分发清单与锁定提交内的 {len(files)} 个文件完全一致", file=sys.stderr)


if __name__ == "__main__":
    try:
        snapshot(sys.argv[1], sys.argv[2], Path(sys.argv[3]))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"共享样例同步失败，未更新快照。{error}")
