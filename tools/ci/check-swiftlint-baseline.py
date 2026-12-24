#!/usr/bin/env python3
"""写死样式与自绘系统控件的存量只减不增（LINT-STYLE-ios）。

    python3 tools/ci/check-swiftlint-baseline.py              检查；违反退出 1，工具或基线读不出退出 2
    python3 tools/ci/check-swiftlint-baseline.py --update     存量减少或原地改动后重写基线；哪条规则变多就拒绝
    python3 tools/ci/check-swiftlint-baseline.py --self-test  反例逐行必须被拦，正例必须放行，比对逻辑自测

规则写在 .swiftlint.yml 的 style_* / native_*，存量在 tools/ci/swiftlint-baseline.json（SwiftLint 自带格式，每行一条，不记真实行号）。
新增的违反由 `swiftlint lint --strict` 直接报；这里管它管不到的四件事：
  1. 存量少了但基线没更新：不更新就等于给以后留了新增的名额；
  2. 有人改大基线，或拿这个文件减掉的名额给别的文件用：按「规则 × 文件」计数，不得超过与 origin/main 的分叉点。
     改名的文件跟着新名字算；从 Foo.swift 新拆出来的 Foo+Bar.swift 可以带走 Foo 的名额，原来就有的文件之间不行。
     匹配范围变了的规则不比（保护路径，归负责人看）；
  3. 有人在代码里用 swiftlint:disable 关掉这两组规则；
  4. 规则写错：SwiftLint 遇到无效配置只警告并跳过这条规则。
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BASELINE = "tools/ci/swiftlint-baseline.json"
CONFIG = ".swiftlint.yml"
FIXTURES = ROOT / "tools/ci/lint-fixtures"
OURS = re.compile(r"(?:style|native)_\w+")
RULE_LINE = re.compile(r"^  ((?:style|native)_\w+):", re.M)
# 决定一条规则管什么的字段；提示、注释改了不算规则变了。
SCOPE_LINE = re.compile(r'^    (regex|included|excluded|match_kinds|excluded_match_kinds):\s*("(?:[^"\\]|\\.)*"|[^#\n]*)')
DISABLE = re.compile(r"swiftlint:disable\S*\s+[^\n]*\b(?:(?:style|native)_\w+|custom_rules|all)\b")
Entry = tuple[str, str, str, str]  # 文件、规则、整行文字、提示（SwiftLint 比对时也看提示）


class ToolError(Exception):
    """swiftlint / git / 基线不可用，不能给出可信结论。"""


def parse(text: str, where: str) -> list[Entry]:
    try:
        return [(e["violation"]["location"]["file"], e["violation"]["ruleIdentifier"], e["text"], e["violation"]["reason"])
                for e in json.loads(text)]
    except (ValueError, KeyError, TypeError) as exc:
        raise ToolError(f"{where} 不是 SwiftLint 基线：{exc!r}") from exc


def render(entries: list[Entry]) -> str:
    """每行一条，按文件与规则排序：两个分支各减各的也容易合并。line 只记「同样的第几处」（SwiftLint 靠它区分一模一样的几行），
    不记真实行号，否则上面加一行就要跟着改基线。"""
    rows, seen = [], Counter()
    for entry in sorted(entries):
        file, rule, text, reason = entry
        seen[entry] += 1
        rows.append(json.dumps({"text": text, "violation": {
            "location": {"file": file, "line": seen[entry]}, "reason": reason, "ruleDescription": "",
            "ruleIdentifier": rule, "ruleName": "", "severity": "error",
        }}, ensure_ascii=False))
    return "[\n" + ",\n".join(rows) + "\n]\n" if rows else "[]\n"


def scan(paths: list[str]) -> list[dict]:
    """不带基线跑一遍，返回 SwiftLint 写出的原始条目（含行号），只留本脚本管的规则。"""
    with tempfile.TemporaryDirectory() as tmp:
        empty, out = Path(tmp, "empty.json"), Path(tmp, "out.json")
        empty.write_text("[]", encoding="utf-8")
        result = subprocess.run(
            ["swiftlint", "lint", "--no-cache", "--quiet", "--config", str(ROOT / CONFIG),
             "--baseline", str(empty), "--write-baseline", str(out), *paths],
            cwd=ROOT, capture_output=True, text=True, check=False,
        )
        if "Invalid configuration" in result.stderr or not out.exists():
            raise ToolError(f"swiftlint 没有正常跑完（退出 {result.returncode}）：\n{result.stderr[-2000:]}")
        entries = json.loads(out.read_text(encoding="utf-8"))
    return [e for e in entries if OURS.fullmatch(e["violation"]["ruleIdentifier"])]


def current() -> list[Entry]:
    return parse(json.dumps(scan([])), "swiftlint 输出")


def compare(now: list[Entry], recorded: list[Entry]) -> list[str]:
    problems = []
    for (file, rule, text, _), count in sorted((Counter(recorded) - Counter(now)).items()):
        problems.append(f"基线里有、代码里没有了（{count} 处）：{file} {rule}：{text.strip()}")
    for (file, rule, text, _), count in sorted((Counter(now) - Counter(recorded)).items()):
        problems.append(f"基线里没有的违反（{count} 处）：{file} {rule}：{text.strip()}")
    return problems


def family(file: str) -> str:
    """Foo.swift、Foo+Bar.swift 都归到 Foo。"""
    return re.sub(r"(?:\+[^/]*)?\.swift$", "", file)


def grown(now: list[Entry], before: list[Entry], old_files: set[str], renames: dict[str, str], exempt: set[str]) -> list[str]:
    known = {renames.get(file, file) for file in old_files}
    was = Counter((renames.get(file, file), rule) for file, rule, *_ in before)
    count = Counter((file, rule) for file, rule, *_ in now if rule not in exempt)
    room = Counter()  # 每组文件比分叉点少了多少，只给新拆出来的文件用
    for file, rule in was.keys() | count.keys():
        room[family(file), rule] += was[file, rule] - count[file, rule]
    return [f"{file} 的 {rule} 从 {was[file, rule]} 处变成 {n} 处，存量只减不增" for (file, rule), n in sorted(count.items())
            if n > was[file, rule] and (file in known or room[family(file), rule] < 0)]


def rule_scopes(config: str) -> dict[str, dict[str, str]]:
    found, name = {}, None
    for line in config.splitlines():
        if re.match(r" {0,2}\w", line):
            match = RULE_LINE.match(line)
            name = match.group(1) if match else None
        elif name and (match := SCOPE_LINE.match(line)):
            found.setdefault(name, {})[match.group(1)] = match.group(2).strip()
    return found


def git(*args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, check=False)


def output(*args: str) -> str:
    result = git(*args)
    if result.returncode:
        raise ToolError(f"git {' '.join(args)} 失败：{result.stderr.strip()}")
    return result.stdout


def grown_since_fork(now: list[Entry]) -> list[str]:
    """和与 origin/main 的分叉点比。线上是部分克隆，旧文件由 git 按需下载；取不到就报错，不放行。"""
    commit = output("merge-base", "origin/main", "HEAD").strip()
    has_baseline = output("ls-tree", "--name-only", commit, "--", BASELINE).strip()
    before = parse(output("show", f"{commit}:{BASELINE}"), f"{commit[:9]} 的基线") if has_baseline else []
    old_rules = rule_scopes(output("show", f"{commit}:{CONFIG}"))
    exempt = {rule for rule, scope in rule_scopes((ROOT / CONFIG).read_text(encoding="utf-8")).items() if scope != old_rules.get(rule)}
    old_files = set(output("ls-tree", "-r", "-z", "--name-only", commit).split("\0"))
    moved = output("diff", "-M", "-z", "--name-status", "--diff-filter=R", commit, "--", "*.swift").split("\0")
    return grown(now, before, old_files, dict(zip(moved[1::3], moved[2::3])), exempt)


def disabled_in_source() -> list[str]:
    found = []
    for top in ("App/Sources", "Packages/Features/Sources", "Packages/DesignSystem/Sources"):
        for path in sorted((ROOT / top).rglob("*.swift")):
            for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                if DISABLE.search(line):
                    found.append(f"{path.relative_to(ROOT)}:{number} 不能在代码里关掉这两组规则，要加例外改 {CONFIG}")
    return found


def check() -> int:
    now, recorded = current(), parse((ROOT / BASELINE).read_text(encoding="utf-8"), BASELINE)
    problems = compare(now, recorded)
    if problems:
        problems.append("先改掉新增的违反；只是减少或原地改动的，运行 python3 tools/ci/check-swiftlint-baseline.py --update 并提交")
    problems += grown_since_fork(recorded) + disabled_in_source()
    print("\n".join(problems) if problems else f"存量 {len(now)} 处，与基线一致，没有增加")
    return 1 if problems else 0


def update() -> int:
    now = current()
    problems = grown_since_fork(now)
    if problems:
        print("\n".join([*problems, "先改掉新增的违反；刚改名的文件先 git add，拆出来的文件要叫 原名+后缀.swift"]))
        return 1
    (ROOT / BASELINE).write_text(render(now), encoding="utf-8")
    print(f"基线已写入 {len(now)} 处")
    return 0


def self_test() -> int:
    a, b = ("A.swift", "style_x", "one", "msg"), ("A.swift", "style_x", "two", "msg")
    assert compare([a, b], [b, a]) == [] and parse(render([b, a]), "自测") == [a, b] and parse(render([]), "自测") == []
    assert len(compare([a], [a, a])) == 1, "少一处要报"
    assert len(compare([a, a], [a])) == 1, "多一处要报"
    assert len(compare([b], [a])) == 2, "删一处、加一处不能抵消"
    split, old = ("A+More.swift", *a[1:]), {"A.swift", "A+Old.swift"}
    assert not grown([b], [a], old, {}, set()) and grown([a], [], old, {}, set()), "同一文件只减不增"
    assert grown([("B.swift", *a[1:])], [a], old, {}, set()), "名额不能挪给别的文件"
    assert not grown([("筛选.swift", *a[1:])], [a], old, {"A.swift": "筛选.swift"}, set()), "改名照旧"
    assert not grown([split], [a], old, {}, set()) and grown([a, split], [a], old, {}, set()), "新拆出来的只能带走减掉的"
    assert grown([("A+Old.swift", *a[1:])], [a], old, {}, set()), "原来就有的文件之间不能挪"
    assert not grown([a, b], [a], old, {}, {"style_x"}), "匹配范围变了的规则不比"
    rule = '  style_x:\n    regex: "a # b"\n    severity: error\n  other:\n    regex: b\n'
    assert rule_scopes(rule) == {"style_x": {"regex": '"a # b"'}} == rule_scopes(rule.replace("error", 'error # "x"').replace('b"', 'b" # x'))
    assert rule_scopes(rule.replace("a #", "c #")) != rule_scopes(rule)
    for line in ("// swiftlint:disable:next style_plain_button", "// swiftlint:disable custom_rules", "// swiftlint:disable:this force_try all"):
        assert DISABLE.search(line), line
    assert not DISABLE.search("// swiftlint:disable:next function_parameter_count")

    rules = set(RULE_LINE.findall((ROOT / CONFIG).read_text(encoding="utf-8")))
    folders = {d.name for d in FIXTURES.iterdir() if OURS.fullmatch(d.name)}
    assert rules and rules == folders, f"规则与样本目录对不上：{sorted(rules ^ folders)}"
    files = [f for d in sorted([*folders, "allowed"]) for f in sorted((FIXTURES / d).rglob("*.swift"))]
    want: set[tuple[str, int, str]] = set()
    for file in files:
        rule, relative = file.relative_to(FIXTURES).parts[0], str(file.relative_to(ROOT))
        for number, line in enumerate(file.read_text(encoding="utf-8").splitlines(), 1):
            if line.endswith("// 拦") or line == "// 下一行拦":
                want.add((relative, number + (line == "// 下一行拦"), rule))
        assert rule == "allowed" or any(w[0] == relative for w in want), f"{relative} 没有标「拦」的行"
    got = {(e["violation"]["location"]["file"], e["violation"]["location"]["line"], e["violation"]["ruleIdentifier"])
           for e in scan([str(f.relative_to(ROOT)) for f in files])}
    for relative, number, rule in sorted(want ^ got):
        print(f"{'没拦住' if (relative, number, rule) in want else '误拦'}：{relative}:{number} {rule}")
    if want != got:
        return 1
    print(f"自测通过：{len(rules)} 条规则、{len(want)} 行反例逐行拦下，正例没有误拦")
    return 0


def main(argv: list[str]) -> int:
    actions = {(): check, ("--update",): update, ("--self-test",): self_test}
    action = actions.get(tuple(argv))
    if action is None:
        print(__doc__)
        return 2
    try:
        return action()
    except (ToolError, OSError) as exc:
        print(f"检查没有跑成：{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
