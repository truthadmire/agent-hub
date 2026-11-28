"""Prepare and run the preregistered Stage 2 evaluation in a new temporary lab."""
import argparse
import hashlib
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from quota_capture import jsonfile, labdir
from quota_run import COMMON, HERE, REPO, build, close, engine_receipt, seed_repository
from rerun_seed import make_seed
from stage2_report import export, ledger, read

EVALUATION = REPO / "docs/evaluation"
PLAN = HERE / "stage2-plan.json"
RATES = EVALUATION / "stage1-authors-data/rates.json"
DEFAULT_OUTPUT = EVALUATION / "stage2-data"
REVIEW_OUTCOMES = {"review_budget", "review_no_progress", "review_blocked"}
PERMISSION_DENIAL = re.compile(
    r"permission.denied|requires (?:approval|permission)|operation not permitted|"
    r"not authorized to run|untrusted workspace|workspace is not trusted|"
    r"sandbox_apply:|cannot be approved in headless|permission was denied",
    re.IGNORECASE,
)


def prepare(lab, simulated, fixture, units=None, launch_limit=None):
    plan = read(PLAN)
    if (plan["launch_limit"] != 50
            or sum(u["launch_limit"] for u in plan["units"]) > plan["launch_limit"]
            or any(u["launch_limit"] != len(u["runs"]) * u["per_run_limit"] for u in plan["units"])):
        raise ValueError("invalid Stage 2 launch allocations")
    if units:
        # A follow-up batch: only the named units, under the budget left from the first lab.
        plan["units"] = [u for u in plan["units"] if u["id"] in units]
        if not plan["units"]:
            raise ValueError("no matching Stage 2 units")
        plan["launch_limit"] = min(50, launch_limit or 50)
        if sum(u["launch_limit"] for u in plan["units"]) > plan["launch_limit"]:
            raise ValueError("selected units exceed the remaining launch budget")
        jsonfile(lab / PLAN.name, plan)
    else:
        shutil.copyfile(PLAN, lab / PLAN.name)
    shutil.copyfile(RATES, lab / "rates.json")
    (lab / "launches.jsonl").touch(exist_ok=False)
    jsonfile(lab / "registration.json", dict(registered_unix=time.time(), simulated=simulated,
             scorer_sha256={name: hashlib.sha256((HERE / name).read_bytes()).hexdigest()
                            for name in ("rerun_seed.py", "rerun_hard.py")}))
    executables = {p: str(HERE / "stage2_fixture.py") if simulated else shutil.which(p)
                   for p in ("codex", "agy")}
    if not all(executables.values()):
        raise ValueError("Both subscription executables must be on PATH.")
    jsonfile(lab / "settings.json", dict(executables=executables, simulated=simulated, fixture=fixture))
    for unit in plan["units"]:
        for spec in unit["runs"]:
            stage(lab, plan, unit, spec)
    return plan


def stage(lab, plan, unit, spec):
    run = lab / spec["id"]
    run.mkdir()
    source = run / "seed"
    make_seed(source, level=2)
    pair = plan["pairs"].get(spec["pair"])
    article = None
    if pair:
        saved = read(EVALUATION / pair["archive"])
        relatives = {"brief.md": "brief", "notes/interview.md": "interview", "chapters/01.md": "seed_article"}
        if (saved["tree"] != plan["seed_tree"]
                or any((source / path).read_bytes() != saved[key].encode() for path, key in relatives.items())
                or saved["attempts"][0]["changedPaths"] != ["chapters/01.md"]
                or saved["attempts"][0]["integratedCommit"] != pair["snapshot"]
                or saved["attempts"][0]["model"] != spec["lead"]["model"]):
            raise ValueError(f"archive changed: {pair['archive']}")
        article = saved[pair["field"]]
    tree, head, baseline = seed_repository(source, plan["seed_tree"], article, pair["tree"] if pair else None)
    info = dict(spec, unit=unit["id"], tree=tree, head=head, baseline=baseline, archive=pair,
                review=unit["review"], review_rounds=unit["review_rounds"], reviewer_revises=unit["reviewer_revises"])
    jsonfile(run / "input.json", info)
    names = {"codex": "codex", "agy": "antigravity"}
    review = unit["review"]
    jsonfile(run / "engine.json", dict(lead=names[spec["lead"]["provider"]],
             review=names[review["provider"]] if review else None, reviewRounds=unit["review_rounds"],
             reviewerRevises=unit["reviewer_revises"], launchLimit=unit["per_run_limit"],
             paired=bool(pair), tree=tree, baseline=baseline))
    goal = COMMON + "保留五节及图签、录音字幕和正文的照片回指，按约稿的刊登格式校实，正文至少三千个汉字。"
    (run / "goal.txt").write_text(goal)
    (run / "bin").mkdir()
    for provider in {role["provider"] for role in (spec["lead"], review) if role}:
        wrapper = run / "bin" / provider
        command = shlex.join([sys.executable, "-B", str(HERE / "quota_capture.py"), provider, str(run)])
        wrapper.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
        wrapper.chmod(0o700)


def permission_block(run, task):
    if any(a.get("provider") == "antigravity" and a.get("failureKind") == "permission"
           for a in (task or {}).get("attempts", [])):
        return True
    if task and task["state"] == "completed":
        return False
    # Also catch host/sandbox errors that stop the stream before the Hub can classify it.
    for folder in run.glob("call-*"):
        for name in ("stderr.txt", "stdout.jsonl"):
            path = folder / name
            if path.is_file() and PERMISSION_DENIAL.search(path.read_text(errors="replace")):
                return True
    return False


def run_batch(lab, plan, output):
    status = {"units": {}, "runs": {}, "complete": False, "s1b_permission_block": False}
    try:
        for unit in plan["units"]:
            name = unit["id"]
            if status["s1b_permission_block"] and name in {"C3", "C4"}:
                status["units"][name] = "skipped_s1b_permission"
                for spec in unit["runs"]:
                    status["runs"][spec["id"]] = "skipped_s1b_permission"
            else:
                for spec in unit["runs"]:
                    run = lab / spec["id"]
                    status["runs"][run.name] = "running"
                    save(lab, output, status)
                    try:
                        exit_code = run_engine(lab, run, spec, unit)
                    except KeyboardInterrupt:
                        status["runs"][run.name] = "interrupted"
                        status["units"][name] = "interrupted"
                        raise
                    task = read(run / "task.json", default=None)
                    if name == "S1b" and permission_block(run, task):
                        status["s1b_permission_block"] = True
                    outcome = "incomplete"
                    if exit_code == 0 and task:
                        if task["state"] == "completed":
                            outcome = "completed"
                        elif task.get("attentionReason") in REVIEW_OUTCOMES:
                            outcome = "review_outcome"
                    status["runs"][run.name] = outcome
                    save(lab, output, status)
                status["units"][name] = ("measured" if all(status["runs"][s["id"]] in {"completed", "review_outcome"}
                                                            for s in unit["runs"]) else "incomplete")
            save(lab, output, status)
        status["complete"] = all(s == "measured" for s in status["units"].values())
        return 0 if status["complete"] else 2
    finally:
        save(lab, output, status)


def save(lab, output, status):
    pending = lab / "status.pending"
    jsonfile(pending, status)
    pending.replace(lab / "status.json")
    export(lab, output)


def run_engine(lab, run, spec, unit):
    cmd = [str(lab / "QuotaEngine"), str(run), spec["lead"]["model"],
           unit["review"]["model"] if unit["review"] else ""]
    with subprocess.Popen(cmd) as process:
        try:
            return process.wait()
        except KeyboardInterrupt:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="run only the bundled substitute CLIs")
    parser.add_argument("--fixture", choices=("success", "permission"), default="success")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--link-only", action="store_true", help="dry run using already built SwiftPM modules")
    parser.add_argument("--units", help="comma-separated unit IDs for a follow-up batch, e.g. C3,C4")
    parser.add_argument("--launch-limit", type=int, help="launch cap for a follow-up batch")
    args = parser.parse_args()
    if not args.dry_run and (args.link_only or args.fixture != "success"):
        parser.error("fixture options require --dry-run")
    os.umask(0o077)
    lab = labdir(tempfile.mkdtemp(prefix="agenthub-quota.stage2.", dir=os.environ.get("TMPDIR")))
    print(f"Stage 2 lab: {lab}", flush=True)
    output = (args.output or (lab / "export" if args.dry_run else DEFAULT_OUTPUT)).resolve()
    if args.dry_run and output == DEFAULT_OUTPUT:
        parser.error("dry-run results must use a separate output directory")
    print(f"Stage 2 export: {output}", flush=True)

    def interrupted(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    try:
        units = set(args.units.split(",")) if args.units else None
        plan = prepare(lab, args.dry_run, args.fixture, units, args.launch_limit)
        build(lab, compile_package=not args.link_only)
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
        jsonfile(lab / "engine-build.json", engine_receipt(lab, revision))
        return run_batch(lab, plan, output)
    except KeyboardInterrupt:
        return 130
    finally:
        close(lab)
        if (lab / "settings.json").is_file():
            print(f"CLI starts reserved: {len(ledger(lab))}/{read(lab / PLAN.name)['launch_limit']}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
