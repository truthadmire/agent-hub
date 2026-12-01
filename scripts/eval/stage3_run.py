"""Run the registered code evaluation through the real Hub engine."""
import argparse
import os
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from quota_capture import jsonfile, labdir
from quota_run import build, close, engine_receipt, seed_repository
from stage2_report import ledger, read
from stage2_run import REVIEW_OUTCOMES, run_engine
from stage3_common import (CHECK, DEFAULT_OUTPUT, HERE, PLAN, RATES, REFERENCES, REPO, SEED,
                           command_state, git, scorer_hashes, verified_commit)
from stage3_report import export


GOAL = ("修复 ISSUE.md 中列出的全部问题，并实现其中两项需求。所有行为以 docs/SPEC.md 为准。"
        "保留原有测试及规格，保持测试通过，为修复补充测试。仅使用 Python 标准库。"
        "保持 ISSUE.md 不变。只在当前实验工作树中操作。")
PROVIDERS = {"codex": "codex", "agy": "antigravity"}
CODE_OUTCOMES = REVIEW_OUTCOMES | {"repair_budget", "no_progress", "attempt_budget", "merge_conflict"}


def prepare(lab, simulated, units, launch_limit, runs=()):
    plan = read(PLAN)
    if (plan["launch_limit"] != 52 or sum(u["launch_limit"] for u in plan["units"]) != 50
            or [u["id"] for u in plan["units"]] != ["K0", "K1", "K2", "K3", "K4"]
            or plan["verification_commands"] != [CHECK] or plan["work_mode"] != "code"
            or plan["scorer_sha256"] != scorer_hashes()):
        raise ValueError("Stage 3 registration or scorer differs from the calibrated version")
    missing = set(units) - {u["id"] for u in plan["units"]}
    if missing:
        raise ValueError("unknown unit(s): " + ", ".join(sorted(missing)))
    if units:
        plan["units"] = [u for u in plan["units"] if u["id"] in units]
    if runs:
        known = {spec["id"] for u in plan["units"] for spec in u["runs"]}
        if set(runs) - known:
            raise ValueError("unknown run(s): " + ", ".join(sorted(set(runs) - known)))
        for u in plan["units"]:
            u["runs"] = [spec for spec in u["runs"] if spec["id"] in runs]
        plan["units"] = [u for u in plan["units"] if u["runs"]]
    if launch_limit is not None:
        plan["launch_limit"] = launch_limit
    executables = {}
    for unit in plan["units"]:
        for spec in unit["runs"]:
            for role in roles_for(spec, unit).values():
                provider = role["provider"]
                if provider not in executables:
                    executables[provider] = (str(HERE / "stage3_fixture.py") if simulated
                                             else shutil.which(provider))
    if not all(executables.values()):
        raise ValueError("the registered subscription executables must be on PATH")
    if sum(len((SEED / path).read_text()) for path in REFERENCES) > 14000:
        raise ValueError("registered review sources exceed 14,000 characters")
    jsonfile(lab / PLAN.name, plan)
    shutil.copyfile(RATES, lab / "rates.json")
    (lab / "launches.jsonl").touch(exist_ok=False)
    jsonfile(lab / "registration.json", dict(registered_unix=time.time(), simulated=simulated,
                                             scorer_sha256=scorer_hashes(), seed_tree=plan["seed_tree"]))
    jsonfile(lab / "settings.json", dict(executables=executables, simulated=simulated,
                                        fixture="stage3"))
    return plan


def roles_for(spec, unit):
    roles = {"lead": spec["lead"], **unit.get("extra_roles", {})}
    if unit["review"]:
        roles["review"] = unit["review"]
    return roles


def save_delivery(run, task, input_info):
    """Save the integrated Git snapshot, even at a measured attention state."""
    commit = (task.get("workspace") or {}).get("snapshot")
    if not commit:
        return None
    repo = run / "seed"
    tree = verified_commit(repo, commit)
    # The initial seed alone is not a delivery. A successful, unchanged author
    # integration does qualify and retains its actual check state.
    if not any(a.get("integratedCommit") for a in task.get("attempts", [])):
        return None
    delivery = dict(commit=commit, tree=tree, check_state=command_state(task, commit),
                    lead=input_info["roles"]["lead"])
    git(repo, "update-ref", "refs/eval/delivery", commit)
    jsonfile(run / "delivery.json", delivery)
    return delivery


def stage(lab, plan, unit, spec, cap, pair):
    run = lab / spec["id"]
    run.mkdir()
    source = run / "seed"
    shutil.copytree(SEED, source, ignore=shutil.ignore_patterns("__pycache__", ".DS_Store", ".git"))
    seed_tree, _, baseline = seed_repository(source, plan["seed_tree"])
    pair_paths = []
    if pair:
        original = lab / spec["pair"] / "seed"
        if pair["lead"] != spec["lead"] or verified_commit(original, pair["commit"]) != pair["tree"]:
            raise ValueError(f"paired delivery failed validation: {spec['pair']}")
        git(source, "fetch", "--no-tags", "--no-write-fetch-head", str(original), pair["commit"])
        if verified_commit(source, pair["commit"]) != pair["tree"]:
            raise ValueError("copied paired Git tree hash does not match delivery")
        git(source, "merge-base", "--is-ancestor", baseline, pair["commit"])
        git(source, "update-ref", "refs/eval/pair", pair["commit"])
        pair_paths = git(source, "diff", "--name-only", "--no-renames", "-z",
                         baseline, pair["commit"], binary=True).decode().strip("\0").split("\0")
        pair_paths = [path for path in pair_paths if path]
    roles = roles_for(spec, unit)
    info = dict(spec, unit=unit["id"], baseline=baseline, seed_tree=seed_tree, start=pair,
                roles=roles, launch_cap=cap, review_rounds=unit["review_rounds"],
                reviewer_revises=unit["reviewer_revises"])
    jsonfile(run / "input.json", info)
    jsonfile(run / "engine.json", dict(
        roles={key: dict(value, provider=PROVIDERS[value["provider"]]) for key, value in roles.items()},
        reviewRounds=unit["review_rounds"], reviewerRevises=unit["reviewer_revises"],
        launchLimit=cap, baseline=baseline, pairCommit=pair["commit"] if pair else None,
        pairTree=pair["tree"] if pair else None, pairPaths=pair_paths,
        verificationCommands=plan["verification_commands"]))
    (run / "goal.txt").write_text(GOAL)
    (run / "bin").mkdir()
    for provider in {role["provider"] for role in roles.values()}:
        wrapper = run / "bin" / provider
        command = shlex.join([sys.executable, "-B", str(HERE / "quota_capture.py"), provider, str(run)])
        wrapper.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
        wrapper.chmod(0o700)
    return run, info


def run_batch(lab, plan, output):
    status = {"units": {}, "runs": {}, "complete": False}

    def save():
        pending = lab / "status.pending"
        jsonfile(pending, status)
        pending.replace(lab / "status.json")
        export(lab, output)

    try:
        for unit in plan["units"]:
            name = unit["id"]
            for index, spec in enumerate(unit["runs"]):
                run_id = spec["id"]
                rows = ledger(lab)
                global_left = plan["launch_limit"] - len(rows)
                unit_left = unit["launch_limit"] - sum(row["unit"] == name for row in rows)
                pair = read(lab / spec["pair"] / "delivery.json") if spec["pair"] else None
                if global_left <= 0 or unit_left <= 0:
                    status["runs"][run_id] = "skipped_budget"
                    save()
                    continue
                if spec["pair"] and pair is None:
                    status["runs"][run_id] = "skipped_missing_delivery"
                    save()
                    continue
                # Preserve one initial slot for each remaining K0 replicate if
                # the unit budget can still afford them. Other units fit their caps.
                later = len(unit["runs"]) - index - 1
                fair_cap = max(1, unit_left - later) if name == "K0" else unit_left
                cap = min(global_left, fair_cap, unit["per_run_limit"])
                run, info = stage(lab, plan, unit, spec, cap, pair)
                status["runs"][run_id] = "running"
                try:
                    exit_code = run_engine(lab, run, spec, unit)
                except KeyboardInterrupt:
                    status["runs"][run_id] = "interrupted"
                    status["units"][name] = "interrupted"
                    raise
                task = read(run / "task.json", {})
                save_delivery(run, task, info)
                outcome = "incomplete"
                if exit_code == 0 and task.get("state") == "completed":
                    outcome = "completed"
                elif exit_code == 0 and task.get("attentionReason") in CODE_OUTCOMES:
                    outcome = "review_outcome" if task["attentionReason"] in REVIEW_OUTCOMES else "code_outcome"
                status["runs"][run_id] = outcome
                save()
            status["units"][name] = ("measured" if all(status["runs"][s["id"]]
                                     in {"completed", "review_outcome", "code_outcome"}
                                     for s in unit["runs"]) else "incomplete")
            save()
        status["complete"] = all(state == "measured" for state in status["units"].values())
        return 0 if status["complete"] else 2
    finally:
        save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="run bundled substitutes only")
    parser.add_argument("--link-only", action="store_true", help="dry run using existing SwiftPM modules")
    parser.add_argument("--units", help="comma-separated units in the same batch, e.g. K0,K3")
    parser.add_argument("--runs", help="comma-separated run IDs within the selected units, e.g. K0-H1,K2-H1")
    parser.add_argument("--launch-limit", type=int, help="batch cap, from 1 to 52")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.link_only and not args.dry_run:
        parser.error("--link-only requires --dry-run")
    if args.launch_limit is not None and not 1 <= args.launch_limit <= 52:
        parser.error("--launch-limit must be between 1 and 52")
    os.umask(0o077)
    lab = labdir(tempfile.mkdtemp(prefix="agenthub-quota.stage3.", dir=os.environ.get("TMPDIR")))
    print(f"Stage 3 lab: {lab}", flush=True)
    output = (args.output or (lab / "export" if args.dry_run else DEFAULT_OUTPUT)).resolve()
    if args.dry_run and output == DEFAULT_OUTPUT:
        parser.error("dry-run results must use a separate output directory")
    print(f"Stage 3 export: {output}", flush=True)

    def interrupted(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, interrupted)
    try:
        units = [s.strip() for s in args.units.split(",")] if args.units else []
        runs = [s.strip() for s in args.runs.split(",")] if args.runs else []
        plan = prepare(lab, args.dry_run, units, args.launch_limit, runs)
        build(lab, compile_package=not args.link_only)
        revision = git(REPO, "rev-parse", "HEAD")
        jsonfile(lab / "engine-build.json", engine_receipt(lab, revision))
        return run_batch(lab, plan, output)
    except KeyboardInterrupt:
        return 130
    finally:
        close(lab)
        if (lab / "launches.jsonl").exists():
            print(f"CLI starts reserved: {len(ledger(lab))}/{read(lab / PLAN.name)['launch_limit']}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
