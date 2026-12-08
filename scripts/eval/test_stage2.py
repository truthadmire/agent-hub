import concurrent.futures
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from quota_capture import jsonfile, reserve
from stage2_report import changes, embedded_sources, ledger, read, tokens
from stage2_run import PLAN, permission_block, run_engine


class Stage2Test(unittest.TestCase):
    def test_concurrent_global_cap(self):
        # Make over 50 reservations possible at run/unit level to test the
        # independent absolute cap even if the lab copy has an inflated limit.
        plan = {"launch_limit": 100, "units": [
            {"id": "fixture", "per_run_limit": 100, "launch_limit": 100, "runs": [{"id": "run"}]}]}
        with tempfile.TemporaryDirectory() as temp:
            lab = Path(temp)
            jsonfile(lab / PLAN.name, plan)

            def launch(_):
                try:
                    return reserve(lab, {"run": "run"})
                except RuntimeError:
                    return None

            with concurrent.futures.ThreadPoolExecutor(max_workers=16) as workers:
                numbers = list(workers.map(launch, range(80)))
            self.assertEqual(sorted(n for n in numbers if n is not None), list(range(1, 51)))
            self.assertEqual(len(ledger(lab)), 50)

    def test_registered_caps(self):
        plan = read(PLAN)
        self.assertEqual(sum(u["launch_limit"] for u in plan["units"]), 48)
        with tempfile.TemporaryDirectory() as temp:
            lab = Path(temp)
            jsonfile(lab / PLAN.name, plan)
            with self.assertRaises(ValueError):
                reserve(lab, {"stage": "probe"})
            self.assertEqual(reserve(lab, {"run": "S1b-1"}), 1)
            with self.assertRaises(RuntimeError):
                reserve(lab, {"run": "S1b-1"})
            self.assertEqual(reserve(lab, {"run": "S1b-2"}), 2)
            plan["units"][0]["launch_limit"] = 2
            jsonfile(lab / PLAN.name, plan)
            with self.assertRaises(RuntimeError):
                reserve(lab, {"run": "S1b-3"})

    def test_terminal_usage(self):
        rate = dict(uncached=2, cached=1, output=4)
        usage = dict(input_tokens=10, cached_input_tokens=7, output_tokens=2, cache_read_tokens=20)
        receipt = [{"raw": usage}]
        codex = tokens(receipt, "codex", rate, "credits")
        agy = tokens(receipt, "agy", rate, "USD")
        self.assertEqual((codex["uncached"], codex["raw_total"], codex["weighted"]), (3, 12, 21e-6))
        self.assertEqual((agy["uncached"], agy["including_cache"], agy["weighted"]), (10, 32, 48e-6))
        self.assertIsNone(tokens([], "agy", rate, "USD")["weighted"])

    def test_sources_require_full_named_blocks(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp)
            (source / "notes").mkdir()
            (source / "notes/interview.md").write_text("interview line one\nand two\n")
            (source / "brief.md").write_text("brief\n")
            prompt = "goal names brief.md and notes/interview.md\n=== brief.md (reference) ===\nbrief\n\n"
            prompt += "=== notes/interview.md (reference) ===\ninterview line one\n(truncated)"
            self.assertEqual(embedded_sources(prompt, source), {"brief.md": True, "notes/interview.md": False})

    def test_score_delta_and_permission_fallback(self):
        def grade(statuses):
            return {"facts": {str(i): dict(status=status, values=[status]) for i, status in enumerate(statuses)}}
        before = grade(["correct", "seed_wrong", "new_wrong", "correct"])
        after = grade(["missing", "correct", "new_wrong", "new_wrong"])
        delta = changes(before, after)
        self.assertEqual((delta["recovered"], delta["new_wrong"], delta["broken"]), (1, 1, 2))
        with tempfile.TemporaryDirectory() as temp:
            run = Path(temp)
            (run / "call-01").mkdir()
            (run / "call-01/stderr.txt").write_text("sandbox_apply: Operation not permitted")
            self.assertTrue(permission_block(run, None))
            self.assertFalse(permission_block(run, {"state": "completed"}))

    def test_interrupt_stops_engine_before_returning(self):
        process = MagicMock()
        process.__enter__.return_value = process
        process.wait.side_effect = [KeyboardInterrupt, subprocess.TimeoutExpired("fixture", 5), 0]
        with patch("stage2_run.subprocess.Popen", return_value=process):
            with self.assertRaises(KeyboardInterrupt):
                run_engine(Path("/tmp/lab"), Path("/tmp/lab/run"), {"lead": {"model": "fixture"}}, {"review": None})
        process.terminate.assert_called_once_with()
        process.kill.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
