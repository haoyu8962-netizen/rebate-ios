#!/usr/bin/env python3
"""托管分组的保护用例。仅需 Python 和 bash，运行时不改工程、不调用 Xcode。"""
import collections
import re
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

ci = runpy.run_path(str(Path(__file__).with_name("hosted-verify.py")))
plan, program, check = ci["plan"], ci["program"], ci["check"]
CASES = ["PkgTests/A/testA()", "NewTests/B/testB()"] + [
    f"{target}/A{i}/test{j}()" for target in ("CouliTests", "CouliUITests")
    for i in range(7) for j in range(i + 1)
]


def enumeration(ids=CASES):
    return {"errors": [], "values": [{"disabledTests": [],
            "enabledTests": [{"identifier": s} for s in ids]}]}


class HostedVerify(unittest.TestCase):
    def test_every_case_once_and_stable_order(self):
        rows = CASES + ["CouliTests/Base"]
        matrix = plan(enumeration(rows), True, True)
        self.assertEqual(matrix, plan(enumeration(reversed(rows)), True, True))
        self.assertEqual(sum("CouliTests/Base" in p.get("select", []) for p in matrix["include"]), 1)
        used = []
        for part in matrix["include"]:
            if "select" in part:
                selected = [c for s in part["select"] for c in CASES if c.startswith(s + "/")]
                ci["check_cases"](part, set(selected))
                used.extend(selected)
        self.assertCountEqual(used, CASES)

    def test_invalid_or_empty_plans_fail(self):
        for invalid in (enumeration([]), enumeration(CASES * 2), enumeration(CASES + ["??"]),
                        dict(enumeration(), errors=["Xcode"])):
            with self.assertRaises(ValueError):
                plan(invalid, False, False)
        with self.assertRaises(ValueError):
            program({"part": "app1", "select": ["A/Bad;exit"]})

    def test_same_count_different_identifiers_fails(self):
        expected = plan(enumeration(), False, False)["include"][0]
        with self.assertRaises(ValueError):
            ci["check_cases"](expected, {"PkgTests/A/testA()", "OtherTests/B/testB()"})

    def test_result_identity_includes_bundle_and_deduplicates_retries(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "A/testA()", "result": "Passed"}
        nodes = [{"nodeType": kind, "name": name, "children": [case, case]}
                 for kind, name in (("Unit test bundle", "Pkg"), ("UI test bundle", "App"))]
        self.assertEqual(set(ci["executed"](nodes)), {"Pkg/A/testA()", "App/A/testA()"})

    def test_interrupted_case_requires_a_completed_retry(self):
        case = {"nodeType": "Test Case", "nodeIdentifier": "A/testA()", "result": "Failed"}
        self.assertFalse(list(ci["executed"]([case], "Pkg")))
        self.assertEqual(list(ci["executed"]([case, dict(case, result="Passed")], "Pkg")),
                         ["Pkg/A/testA()"])

    def test_all_original_steps_and_retry_rules(self):
        original = ci["VERIFY"].read_text()
        parts = plan(enumeration(), True, True)["include"]
        build = program()
        scripts = {e["part"]: program(e) for e in parts}
        for script in [build, *scripts.values()]:
            subprocess.run(["/bin/bash", "-n"], input=script, text=True, check=True)
        def steps(script):
            return collections.Counter(re.findall(r"^\s*step (.+)$", script, re.M))
        # 构建 + 一份通用 Debug 入口 + 七项视觉复测，恰好包含原脚本全部步骤。
        visual = "".join(scripts[k] for k in ci["VISUAL"])
        all_steps = steps(build)
        all_steps.update(s for s in steps(scripts["packages"]) if " test_debug " in s)
        all_steps.update(s for s in steps(visual) if " visual_group " in s)
        self.assertEqual(list((steps(original) - all_steps).elements()), [])
        self.assertEqual(sum((all_steps - steps(original)).values()), 1)  # 枚举
        for name in ci["DEBUG"]:
            script = scripts[name]
            self.assertIn("if report_retried_tests; then", script)
            self.assertIn("-retry-tests-on-failure -only-testing:", script)
            self.assertIn('xcb "$@" -resultBundlePath "$result" test-without-building "${only[@]}"',
                          script)

    def test_cancel_missing_result_or_too_many_retries_fails(self):
        for wallet in (True, False):
            for profile in (True, False):
                matrix = plan(enumeration(), wallet, profile)
                results = {e["part"]: "0" for e in matrix["include"]}
                results.update(app1="1", ui4="1")
                check("success", "success", matrix, results)
                for failure in ("cancelled", "failure", "skipped"):
                    with self.assertRaises(ValueError):
                        check("success", failure, matrix, results)
                for value in ("", "-1", "1", "unknown"):
                    with self.assertRaises(ValueError):
                        check("success", "success", matrix, dict(results, packages=value))
                for name in results:
                    with self.assertRaises(ValueError):
                        check("success", "success", matrix, {k: v for k, v in results.items() if k != name})

    def test_idle_process_fails_and_changing_logs_are_distinguishable(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs = Path(tmp)
            log = logs / "test.log"
            log.write_bytes(b"x")
            first = ci["progress"](logs)
            log.write_bytes(b"xx")
            self.assertNotEqual(first, ci["progress"](logs))
            with patch.dict(ci["run"].__globals__, HEARTBEAT=0.05, IDLE_LIMIT=0.1):
                with self.assertRaisesRegex(SystemExit, "日志连续"):
                    ci["run"]("exec sleep 5", logs)

    def test_bash_failure_is_not_hidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(SystemExit) as failure:
                ci["run"]("exit 17", Path(tmp))
            self.assertEqual(failure.exception.code, 17)


if __name__ == "__main__":
    unittest.main()
