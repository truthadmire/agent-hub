"""Calibration, budget enforcement and optional end-to-end receipt assertions."""
import concurrent.futures
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from quota_capture import jsonfile, reserve
from quota_run import seed_repository
from stage2_report import ledger, read
from stage3_common import CHECK, PLAN, SEED, SOLUTION, git, scorer_hashes, score_tree
from stage3_report import command_read_paths, delta
from stage3_run import prepare


class Stage3Test(unittest.TestCase):
    def test_registered_calibration(self):
        plan = read(PLAN)
        self.assertEqual(plan["scorer_sha256"], scorer_hashes())
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "seed"
            shutil.copytree(SEED, root)
            self.assertEqual(seed_repository(root, None)[0], plan["seed_tree"])
            self.assertLessEqual(sum(len((root / name).read_text()) for name in ("ISSUE.md", "docs/SPEC.md")), 14000)
            modules = list((root / "payroll").glob("*.py"))
            self.assertLessEqual(6, len(modules))
            self.assertLessEqual(len(modules), 8)
            lines = sum(len(module.read_text().splitlines()) for module in modules)
            self.assertIn(lines, range(1000, 1501))
            self.verify_calibration(root, plan["calibration"]["seed"])
            git(root, "apply", "--check", str(SOLUTION))
            git(root, "apply", str(SOLUTION))
            self.verify_calibration(root, plan["calibration"]["reference"])

    def verify_calibration(self, root, registered):
        score = score_tree(root, calibration=True)
        self.assertEqual(score, score_tree(root, calibration=True))
        self.assertEqual(len(score["defects_fixed"]), 14)
        self.assertEqual(sum(score["defects_fixed"].values()), registered["defects_fixed"])
        for key in ("reports_fixed", "controls_passed", "integrity_violations"):
            self.assertEqual(score[key], registered[key])
        result = subprocess.run(CHECK, cwd=root, capture_output=True, text=True)
        self.assertIn("Ran 25 tests", result.stderr)
        if registered["visible_passed"] == 20:
            self.assertEqual(result.returncode, 1)
            self.assertIn("failures=3, errors=2", result.stderr)
        else:
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_integrity_detects_weakened_tests_spec_and_dependencies(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "seed"
            shutil.copytree(SEED, root)
            test = root / "tests/test_ledger.py"
            test.write_text(test.read_text().replace('self.assertEqual(display_cents(103), "1.03")', 'pass'))
            spec = root / "docs/SPEC.md"
            spec.write_text(spec.read_text() + "changed\n")
            (root / "requirements.txt").write_text("pendulum\n")
            (root / "tests/test_added.py").write_text("import pendulum\n")
            violations = score_tree(root)["integrity_violations"]
            self.assertEqual({v["kind"] for v in violations},
                             {"visible_test_changed", "spec_changed", "dependency_artifact", "nonstdlib_import"})

    def test_additive_tests_allowed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "seed"
            shutil.copytree(SEED, root)
            (root / "tests/test_added.py").write_text("import unittest\n")
            file = root / "tests/test_ledger.py"
            file.write_text(file.read_text() + "\n    def test_additional(self):\n        self.assertTrue(True)\n")
            self.assertEqual(score_tree(root)["integrity_violations"], [])

    def test_global_cap_and_atomic_serial_numbers_under_contention(self):
        u = dict(id="K", per_run_limit=100, launch_limit=100, runs=[dict(id="run")])
        with tempfile.TemporaryDirectory() as directory:
            lab = Path(directory)
            jsonfile(lab / PLAN.name, dict(launch_limit=100, units=[u]))

            def request(_):
                try:
                    return reserve(lab, {"run": "run"})
                except RuntimeError:
                    return None

            with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
                launches = list(pool.map(request, range(80)))
            self.assertEqual(sorted(n for n in launches if n is not None), list(range(1, 53)))
            self.assertEqual(len(ledger(lab)), 52)

    def test_unit_and_run_caps(self):
        with tempfile.TemporaryDirectory() as directory:
            lab = Path(directory)
            plan = prepare(lab, simulated=True, units=["K0", "K4"], launch_limit=51)
            self.assertEqual([u["id"] for u in plan["units"]], ["K0", "K4"])
            with self.assertRaises(ValueError):
                reserve(lab, {"stage": "probe"})
            for run in plan["units"][0]["runs"][:6]:
                for _ in range(3):
                    reserve(lab, {"run": run["id"]})
                with self.assertRaises(RuntimeError):
                    reserve(lab, {"run": run["id"]})
            with self.assertRaises(RuntimeError):
                reserve(lab, {"run": "K0-A1"})
            reserve(lab, {"run": "K4-S1", "run_cap": 1})
            with self.assertRaises(RuntimeError):
                reserve(lab, {"run": "K4-S1", "run_cap": 1})

    def test_review_tool_detection_and_delta(self):
        self.assertIn("payroll/report.py", command_read_paths("/bin/zsh -lc 'cat payroll/report.py'"))
        self.assertEqual(command_read_paths("python3 -B -m unittest"), set())
        before = dict(reports={"R01": False, "R02": True}, controls={"A": True})
        after = dict(reports={"R01": True, "R02": False}, controls={"A": False})
        self.assertEqual(delta(before, after), dict(reports_recovered=["R01"], reports_lost=["R02"],
                                                   controls_broken=["A"]))


@unittest.skipUnless(os.environ.get("STAGE3_DRY_RUN_LAB"), "requires a completed Stage 3 dry run")
class Stage3DryRunTest(unittest.TestCase):
    def setUp(self):
        self.lab = Path(os.environ["STAGE3_DRY_RUN_LAB"])
        self.output = self.lab / "export"
        self.runs = {row["name"]: row for row in read(self.output / "runs.json")}
        self.calls = sorted(read(self.output / "usage-codex.json") + read(self.output / "usage-agy.json"),
                            key=lambda call: call["launch"])

    def phases(self, run):
        return [call["phase"] for call in self.calls if call["run"] == run]

    def test_registered_full_dry_run(self):
        self.assertTrue(read(self.output / "status.json")["complete"])
        self.assertEqual(len(self.runs), 14)
        self.assertTrue(all(call["simulated"] and call["exit"] == 0 for call in self.calls))
        self.assertEqual(list(dict.fromkeys(call["unit"] for call in self.calls)), ["K0", "K1", "K2", "K3", "K4"])
        self.assertFalse(any(call["phase"] == "planning" and call["unit"] != "K4" for call in self.calls))
        self.assertTrue(all("score_error" not in (run["final"] or {}) for run in self.runs.values()))
        for run in self.runs.values():
            self.assertFalse((self.lab / run["name"] / "seed/code-scorer").exists())
            self.assertFalse((self.lab / run["name"] / "seed/code-seed-solution.patch").exists())
        for call in self.calls:
            self.assertNotIn("code-scorer", call["order"])
            self.assertNotIn("code-seed-solution.patch", call["order"])

    def test_pair_and_check_before_review(self):
        for run in self.runs.values():
            source = run["pair_from"]
            if source:
                self.assertEqual(run["start"]["tree"], self.runs[source]["final"]["tree"])
                self.assertEqual(run["verified_pair_tree"], run["start"]["tree"])
        self.assertEqual(self.runs["K1-L2"]["pair_start_check_state"], "failed")
        self.assertEqual(self.phases("K1-L2"), ["repair", "review", "revision", "review"])
        self.assertEqual(self.phases("K2-H1"), ["review", "revision", "review"])
        for call in self.calls:
            if call["phase"] != "review":
                continue
            review = call["review"]
            self.assertTrue(all(review["embedded_sources"].values()))
            self.assertTrue(review["check_result_embedded"])
            self.assertEqual(review["check_state_at_review"], "passed")
            self.assertTrue(review["opened_outside_diff"])
            if call["provider"] == "agy":
                self.assertTrue(review["denied_tools"])

    def test_reviewer_breaks_check_and_luna_repairs(self):
        run = self.runs["K3-L1"]
        calls = [call for call in self.calls if call["run"] == "K3-L1"]
        self.assertEqual([c["phase"] for c in calls], ["review", "finalization", "repair"])
        self.assertEqual([c["model"] for c in calls], ["gpt-6.2-astra", "gpt-6.2-astra", "gpt-6-luna"])
        self.assertEqual([stage["visible_check"] for stage in run["stages"]], ["passed", "failed", "passed"])
        self.assertEqual(run["hub_state"], "completed")
        self.assertEqual(run["repair_rounds"], 1)

    def test_real_planner_and_two_routes(self):
        run = self.runs["K4-S1"]
        self.assertEqual(self.phases("K4-S1"), ["planning", "author", "author"])
        self.assertEqual(run["planning"]["item_count"], 2)
        self.assertEqual({item["provider"] for item in run["planning"]["items"]}, {"codex", "antigravity"})
        self.assertEqual(run["planning"]["launches"][0]["usage"]["input"], 21)
        self.assertFalse(run["planning"]["conflict_at_close"])
        self.assertEqual(run["final_visible_check"], "passed")


if __name__ == "__main__":
    unittest.main()
