"""Real run of the automatic plan's one escalation.

Starts from the Stage 3 Luna A-L2 delivery (batch A lab), which passes the visible tests but
misses the 06:00 night boundary. The project adds an acceptance command for that boundary and
allows no author repairs, so the failed check goes straight to the escalation the automatic plan
chose. Codex only; Antigravity stays off."""
import argparse
import json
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
from stage2_run import run_engine
from stage3_common import CHECK, HERE, PLAN, RATES, REPO, SEED, git, snapshot_score, verified_commit
from stage3_run import GOAL, save_delivery

SOURCE = Path(tempfile.gettempdir()).resolve() / "agenthub-quota.stage3.3_gw7vog" / "K0-L2" / "seed"
PAIR = dict(commit="e6dd4c9e8b8a34e8b9c2c02965c93adfba318a3e", tree="16b63c2cab8248b11aeb135d4b88448af9da4220")
RUN = "E1-L2"
LEAD = dict(provider="codex", model="gpt-6-luna")
ESCALATION = dict(provider="codex", model="gpt-6.2-astra")
LAUNCH_CAP = 3  # review, finalization, and one spare that the engine must not need
DEFAULT_OUTPUT = REPO / "docs/evaluation/auto-v1-escalation-data"


def prepare(lab, simulated):
    registered = read(PLAN)
    # Inline: the check sandbox reads only the worktree, and nobody can edit an argv.
    acceptance = ["python3", "-I", "-B", "-c", (HERE / "escalation_acceptance.py").read_text()]
    plan = dict(launch_limit=LAUNCH_CAP, work_mode="code", verification_commands=[CHECK, acceptance],
                seed_tree=registered["seed_tree"],
                units=[dict(id="E1", launch_limit=LAUNCH_CAP, per_run_limit=LAUNCH_CAP, review=ESCALATION,
                            runs=[dict(id=RUN, lead=LEAD, pair="K0-L2")])])
    executable = str(HERE / "escalation_fixture.py") if simulated else shutil.which("codex")
    if not executable:
        raise ValueError("the Codex subscription CLI must be on PATH")
    jsonfile(lab / "stage3-plan.json", plan)
    shutil.copyfile(RATES, lab / "rates.json")
    (lab / "launches.jsonl").touch(exist_ok=False)
    jsonfile(lab / "registration.json", dict(registered_unix=time.time(), simulated=simulated,
                                             source_lab=str(SOURCE.parent.parent), pair=PAIR))
    jsonfile(lab / "settings.json", dict(executables=dict(codex=executable), simulated=simulated, fixture="escalation"))
    return plan


def stage(lab, plan):
    run = lab / RUN
    run.mkdir()
    source = run / "seed"
    shutil.copytree(SEED, source, ignore=shutil.ignore_patterns("__pycache__", ".DS_Store", ".git"))
    seed_tree, _, baseline = seed_repository(source, plan["seed_tree"])
    if verified_commit(SOURCE, PAIR["commit"]) != PAIR["tree"]:
        raise ValueError("the archived Luna A-L2 delivery does not match its registered tree")
    git(source, "fetch", "--no-tags", "--no-write-fetch-head", str(SOURCE), PAIR["commit"])
    if verified_commit(source, PAIR["commit"]) != PAIR["tree"]:
        raise ValueError("copied delivery tree differs")
    git(source, "merge-base", "--is-ancestor", baseline, PAIR["commit"])
    git(source, "update-ref", "refs/eval/pair", PAIR["commit"])
    paths = [p for p in git(source, "diff", "--name-only", "--no-renames", "-z", baseline, PAIR["commit"],
                            binary=True).decode().split("\0") if p]
    roles = dict(lead=LEAD, review=ESCALATION)
    info = dict(id=RUN, unit="E1", lead=LEAD, baseline=baseline, seed_tree=seed_tree, start=PAIR, pair="K0-L2",
                roles=roles, launch_cap=LAUNCH_CAP, review_rounds=1, reviewer_revises=True)
    jsonfile(run / "input.json", info)
    jsonfile(run / "engine.json", dict(
        roles=dict(lead=LEAD), reviewRounds=0, reviewerRevises=False, launchLimit=LAUNCH_CAP,
        baseline=baseline, pairCommit=PAIR["commit"], pairTree=PAIR["tree"], pairPaths=paths,
        verificationCommands=plan["verification_commands"], maxRepairs=0, autoPlan=True))
    (run / "goal.txt").write_text(GOAL)
    (run / "bin").mkdir()
    wrapper = run / "bin" / "codex"
    command = shlex.join(map(str, [sys.executable, "-B", HERE / "quota_capture.py", "codex", run]))
    wrapper.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
    wrapper.chmod(0o700)
    return run, info


def export(lab, run, output, exit_code):
    output.mkdir(parents=True, exist_ok=True)
    task = read(run / "task.json", {})
    delivery = save_delivery(run, task, dict(roles=dict(lead=LEAD)))
    score = snapshot_score(run / "seed", delivery["commit"]) if delivery else None
    start = snapshot_score(run / "seed", PAIR["commit"])
    for name in ("task.json", "hub-events.json", "strategy.json", "input.json", "engine.json"):
        if (run / name).is_file():
            shutil.copyfile(run / name, output / name)
    jsonfile(output / "result.json", dict(exit_code=exit_code, state=task.get("state"),
                                          attention=task.get("attentionReason"), launches=ledger(lab),
                                          start_score=start, delivery=delivery, score=score))
    calls = sorted(run.glob("call-*"))
    for call in calls:
        target = output / call.name
        target.mkdir(exist_ok=True)
        for name in ("meta.json", "order.txt", "stdout.jsonl", "stderr.txt", "result.json"):
            if (call / name).is_file():
                shutil.copyfile(call / name, target / name)
    # Session logs carry account IDs and the CLI's own instructions: keep only the token_count events.
    counts = {}
    for session in sorted((lab / "private" / "codex" / ".codex" / "sessions").rglob("rollout-*.jsonl")):
        events = [json.loads(line) for line in session.read_text().splitlines() if line.strip()]
        counts[session.name] = [dict(timestamp=e.get("timestamp"), info=e["payload"].get("info"),
                                     rate_limits=e["payload"].get("rate_limits"))
                                for e in events if e.get("payload", {}).get("type") == "token_count"]
    jsonfile(output / "token-counts.json", counts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="simulated Codex only")
    parser.add_argument("--link-only", action="store_true", help="reuse built SwiftPM modules")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    lab = labdir(tempfile.mkdtemp(prefix="agenthub-quota.escalation.", dir=os.environ.get("TMPDIR")))
    output = (args.output or (lab / "export" if args.dry_run else DEFAULT_OUTPUT)).resolve()
    if args.dry_run and output == DEFAULT_OUTPUT.resolve():
        parser.error("dry-run results must use a separate output directory")
    print(f"Escalation lab: {lab}\nExport: {output}", flush=True)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    try:
        plan = prepare(lab, args.dry_run)
        build(lab, compile_package=not args.link_only)
        revision = git(REPO, "rev-parse", "HEAD")
        jsonfile(lab / "engine-build.json", engine_receipt(lab, revision))
        run, _ = stage(lab, plan)
        unit = dict(review=ESCALATION)
        exit_code = run_engine(lab, run, dict(lead=LEAD), unit)
        export(lab, run, output, exit_code)
        shutil.copyfile(lab / "engine-build.json", output / "engine-build.json")
        return exit_code
    except KeyboardInterrupt:
        return 130
    finally:
        close(lab)
        print(f"CLI starts: {len(ledger(lab))}/{LAUNCH_CAP}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
