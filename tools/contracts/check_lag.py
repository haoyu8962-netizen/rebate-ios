#!/usr/bin/env python3
"""DSX-140。用锁定的共享检查程序比较两个上游主干。只读本地 Git，不依赖上游工作树状态。"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import client_vectors

ROOT = Path(__file__).resolve().parents[2]
CHECKER = ("ci/tokens-lag.ts", "ci/client-vectors.ts", "lib/git.ts", "lib/fsx.ts")


def main_ref(repo):
    target = "refs/remotes/origin/main"
    if subprocess.run(["git", "-C", repo, "show-ref", "--verify", "--quiet", target]).returncode:
        if os.environ.get("GITHUB_ACTIONS") == "true":
            raise ValueError(f"托管构建缺少 {target}，请完整检出上游历史")
        print(f"本地仓库 {repo} 没有 origin/main，以 HEAD 为比较基线", file=sys.stderr)
        target = "HEAD"
    return subprocess.check_output(["git", "-C", repo, "rev-parse", "--verify", target + "^{commit}"],
                                   text=True).strip()


def check(platform, planning):
    platform_ref, planning_ref = main_ref(platform), main_ref(planning)
    path = ROOT / "contract.lock"
    commit = json.loads(path.read_text(encoding="utf-8"))["rebate_platform"]["commit"]
    if not isinstance(commit, str) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("契约提交号无效")
    with tempfile.TemporaryDirectory(prefix="couli-lag-") as tmp:
        directory = Path(tmp).resolve()
        (directory / "package.json").write_text('{"type":"module"}\n', encoding="utf-8")
        for name in CHECKER:
            dest = directory / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(subprocess.check_output(["git", "-C", platform, "show", f"{commit}:tools/{name}"]))
        # 比较对象必须来自上游主干。不可用刚从锁定提交导出的同一份清单和自己作比较。
        current = directory / "client"
        client_vectors.snapshot(platform, platform_ref, current)
        (current / "manifest.json").write_bytes(subprocess.check_output(
            ["git", "-C", platform, "show", f"{platform_ref}:specs/client/manifest.json"]))
        result = subprocess.run([
            "node", directory / "ci/tokens-lag.ts", "--platform", platform, "--platform-ref", platform_ref,
            "--planning", planning, "--planning-ref", planning_ref, "--client-vectors", current,
            "--lock", f"ios={path}",
        ], stdout=subprocess.PIPE)
        if result.returncode not in (0, 1):
            raise ValueError(f"上游检查工具退出 {result.returncode}")
        report = json.loads(result.stdout)
        # 共享工具定义 1 为落后告警，已在 stderr 输出详情。运行异常或无结果仍须失败。
        if (not isinstance(report, dict) or not report.get("client_vectors") or
                not isinstance(report.get("warnings"), list) or bool(report["warnings"]) != bool(result.returncode)):
            raise ValueError("上游检查工具未返回完整的版本检查结果")
        print(result.stdout.decode("utf-8").strip())


if __name__ == "__main__":
    try:
        check(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
    except (ValueError, OSError, KeyError, IndexError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f"TOKENS-LAG 检查未完成。{error}")
