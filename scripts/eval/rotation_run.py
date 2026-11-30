"""Real run of the automatic plan after quota rotation.

Both connections stay on and no author model is set, so the author comes from the live quota of both:
the Codex reading from its last session log and an `agy -p /usage` reading taken just before. The task is
the Stage 3 code seed from scratch. Antigravity quota is read again from this shell after the run. The engine's
own per-attempt reading is off here: injected executables put HubEngine in fixture mode."""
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
from datetime import datetime, timedelta, timezone
from pathlib import Path

from quota_capture import jsonfile, labdir
from quota_run import build, close, engine_receipt, seed_repository
from stage2_report import ledger, read
from stage3_common import CHECK, HERE, PLAN, RATES, REPO, SEED, git, snapshot_score
from stage3_run import GOAL, save_delivery

RUN = "R1"
LAUNCH_CAP = 7  # author, two path-slip continuations, two repairs, escalation review and finalization
USAGE = ["-p", "/usage", "--output-format", "json"]
CODEX_MODELS = ["gpt-6-luna", "gpt-6.2-sol", "gpt-6.2-astra"]
DEFAULT_OUTPUT = REPO / "docs/evaluation/auto-v1-rotation-data"


def read_usage(agy, attempts=3):
    """One read-only quota query; retried because the quota endpoint sometimes times out."""
    errors = []
    for _ in range(attempts):
        with tempfile.TemporaryDirectory(prefix="agy-usage.") as cwd:
            result = subprocess.run([agy, *USAGE], cwd=cwd, capture_output=True, text=True, timeout=60)
        try:
            body = json.loads(result.stdout)
        except json.JSONDecodeError:
            body = {}
        if result.returncode == 0 and body.get("command", {}).get("name") == "usage":
            return body, errors
        errors.append(body.get("error") or result.stderr.strip()[:300])
        time.sleep(3)
    raise RuntimeError("Antigravity quota read failed: " + " | ".join(errors))


def buckets(body):
    return {b["id"]: dict(remaining=b["remaining_fraction"], reset=b["reset_time"])
            for g in body["command"]["data"]["groups"] for b in g["buckets"]}


def synthetic_usage(remaining):
    reset = (datetime.now(timezone.utc) + timedelta(days=4)).strftime("%Y-%m-%dT%H:%M:%SZ")
    soon = (datetime.now(timezone.utc) + timedelta(hours=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return dict(status="SUCCESS", num_turns=0, command=dict(name="usage", data=dict(groups=[
        dict(buckets=[dict(id="gemini-weekly", window="weekly", remaining_fraction=remaining, reset_time=reset),
                      dict(id="gemini-5h", window="5h", remaining_fraction=1, reset_time=soon)]),
        dict(buckets=[dict(id="3p-weekly", window="weekly", remaining_fraction=1, reset_time="1970-01-01T00:00:00Z"),
                      dict(id="3p-5h", window="5h", remaining_fraction=1, reset_time="1970-01-01T00:00:00Z")])])))


def agy_models(agy, simulated):
    if simulated:
        return ["gemini-4-hydrogen-high", "gemini-4-neon-high", "gemini-4-carbon-medium"]
    with tempfile.TemporaryDirectory(prefix="agy-models.") as cwd:
        out = subprocess.run([agy, "models"], cwd=cwd, capture_output=True, text=True, timeout=60, check=True).stdout
    return [line.split("\t", 1)[0] for line in out.splitlines() if line.startswith(("gemini-", "claude-", "gpt-"))]


def prepare(lab, simulated):
    registered = read(PLAN)
    executables = ({p: str(HERE / "stage3_fixture.py") for p in ("codex", "agy")} if simulated
                   else {p: shutil.which(p) for p in ("codex", "agy")})
    if not all(executables.values()):
        raise ValueError("the Codex and Antigravity subscription CLIs must be on PATH")
    plan = dict(launch_limit=LAUNCH_CAP, work_mode="code", verification_commands=[CHECK],
                seed_tree=registered["seed_tree"],
                units=[dict(id="R1", launch_limit=LAUNCH_CAP, per_run_limit=LAUNCH_CAP, review=None,
                            runs=[dict(id=RUN, lead=None, pair=None)])])
    jsonfile(lab / "stage3-plan.json", plan)
    shutil.copyfile(RATES, lab / "rates.json")
    (lab / "launches.jsonl").touch(exist_ok=False)
    jsonfile(lab / "registration.json", dict(registered_unix=time.time(), simulated=simulated))
    jsonfile(lab / "settings.json", dict(executables=executables, simulated=simulated, fixture="stage3"))
    return plan, executables


def stage(lab, plan, usage_file, catalogs):
    run = lab / RUN
    run.mkdir()
    source = run / "seed"
    shutil.copytree(SEED, source, ignore=shutil.ignore_patterns("__pycache__", ".DS_Store", ".git"))
    seed_tree, _, baseline = seed_repository(source, plan["seed_tree"])
    engine = dict(roles=dict(lead=dict(provider="codex", model="")), reviewRounds=0, reviewerRevises=False,
                  launchLimit=LAUNCH_CAP, baseline=baseline, pairCommit=None, pairTree=None, pairPaths=[],
                  verificationCommands=plan["verification_commands"], maxRepairs=2, autoPlan=True,
                  rotation=True, agyUsage=str(usage_file), catalogs=catalogs)
    jsonfile(run / "engine.json", engine)
    (run / "goal.txt").write_text(GOAL)
    (run / "bin").mkdir()
    for provider in ("codex", "agy"):
        command = shlex.join([sys.executable, "-B", str(HERE / "quota_capture.py"), provider, str(run)])
        wrapper = run / "bin" / provider
        wrapper.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
        wrapper.chmod(0o700)
    return run, engine, baseline, seed_tree


def decide(lab, run):
    subprocess.run([str(lab / "QuotaEngine"), str(run), "", "", "--decide"], check=True)
    return read(run / "strategy.json")


def route(run, engine, strategy, baseline, seed_tree):
    names = {"codex": "codex", "antigravity": "agy"}
    lead = dict(provider=names[strategy["authorProvider"]], model=strategy["authorModel"])
    roles = dict(lead=lead)
    if strategy.get("escalationProvider"):
        roles["review"] = dict(provider=names[strategy["escalationProvider"]], model=strategy["escalationModel"])
    engine["roles"] = dict(lead=dict(provider=strategy["authorProvider"], model=strategy["authorModel"]))
    jsonfile(run / "engine.json", engine)
    info = dict(id=RUN, unit="R1", lead=lead, baseline=baseline, seed_tree=seed_tree, start=None, pair=None,
                roles=roles, launch_cap=LAUNCH_CAP, review_rounds=1, reviewer_revises=True)
    jsonfile(run / "input.json", info)
    return info


def run_engine(lab, run, info):
    review = info["roles"].get("review", {}).get("model", "")
    with subprocess.Popen([str(lab / "QuotaEngine"), str(run), info["lead"]["model"], review]) as process:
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


def export(lab, run, output, exit_code, info, usage_before, usage_after):
    output.mkdir(parents=True, exist_ok=True)
    task = read(run / "task.json", {})
    delivery = save_delivery(run, task, info) if task else None
    score = snapshot_score(run / "seed", delivery["commit"]) if delivery else None
    for name in ("task.json", "hub-events.json", "strategy.json", "decision-quota.json", "input.json", "engine.json"):
        if (run / name).is_file():
            shutil.copyfile(run / name, output / name)
    jsonfile(output / "usage-before.json", usage_before)
    if usage_after:
        jsonfile(output / "usage-after.json", usage_after)
    before, after = buckets(usage_before), (buckets(usage_after) if usage_after else {})
    delta = {key: dict(before=before[key]["remaining"], after=after[key]["remaining"],
                       used_points=round((before[key]["remaining"] - after[key]["remaining"]) * 100, 4))
             for key in before if key in after}
    attempts = [dict(id=a.get("id"), provider=a.get("provider"), model=a.get("model"), state=a.get("state"),
                     usage=a.get("usage"), quota=a.get("quota")) for a in task.get("attempts", [])]
    jsonfile(output / "result.json", dict(exit_code=exit_code, state=task.get("state"),
                                          attention=task.get("attentionReason"), launches=ledger(lab),
                                          delivery=delivery, score=score, quota_delta=delta, attempts=attempts))
    for call in sorted(run.glob("call-*")):
        target = output / call.name
        target.mkdir(exist_ok=True)
        for name in ("meta.json", "order.txt", "stdout.jsonl", "stderr.txt"):
            if (call / name).is_file():
                shutil.copyfile(call / name, target / name)
    sessions = sorted((lab / "private" / "codex" / ".codex" / "sessions").rglob("rollout-*.jsonl"))
    counts = {}
    for session in sessions:
        events = [json.loads(line) for line in session.read_text().splitlines() if line.strip()]
        counts[session.name] = [dict(timestamp=e.get("timestamp"), info=e["payload"].get("info"),
                                     rate_limits=e["payload"].get("rate_limits"))
                                for e in events if e.get("payload", {}).get("type") == "token_count"]
    if counts:
        jsonfile(output / "token-counts.json", counts)
    return delta


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true", help="simulated CLIs and quota only")
    parser.add_argument("--link-only", action="store_true", help="reuse built SwiftPM modules")
    parser.add_argument("--any-author", action="store_true", help="run even if the plan keeps a Codex author")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    lab = labdir(tempfile.mkdtemp(prefix="agenthub-quota.rotation.", dir=os.environ.get("TMPDIR")))
    output = (args.output or (lab / "export" if args.dry_run else DEFAULT_OUTPUT)).resolve()
    if args.dry_run and output == DEFAULT_OUTPUT.resolve():
        parser.error("dry-run results must use a separate output directory")
    print(f"Rotation lab: {lab}\nExport: {output}", flush=True)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    exit_code, info, usage_before, usage_after, run = None, None, None, None, None
    try:
        plan, executables = prepare(lab, args.dry_run)
        real_agy = shutil.which("agy") if not args.dry_run else None
        build(lab, compile_package=not args.link_only)
        jsonfile(lab / "engine-build.json", engine_receipt(lab, git(REPO, "rev-parse", "HEAD")))
        catalogs = dict(codex=CODEX_MODELS, antigravity=agy_models(real_agy, args.dry_run))
        usage_before = synthetic_usage(0.786) if args.dry_run else read_usage(real_agy)[0]
        usage_file = lab / "usage-before.json"
        jsonfile(usage_file, usage_before)
        run, engine, baseline, seed_tree = stage(lab, plan, usage_file, catalogs)
        strategy = decide(lab, run)
        if strategy.get("authorProvider") != "antigravity" and not args.any_author:
            print("The plan kept a Codex author; nothing launched. Use --any-author to run anyway.", flush=True)
            return 3
        info = route(run, engine, strategy, baseline, seed_tree)
        exit_code = run_engine(lab, run, info)
        if args.dry_run:
            usage_after = synthetic_usage(0.77)
        else:
            try:
                usage_after = read_usage(real_agy)[0]
            except RuntimeError as error:
                print(error, flush=True)
        delta = export(lab, run, output, exit_code, info, usage_before, usage_after)
        shutil.copyfile(lab / "engine-build.json", output / "engine-build.json")
        print(json.dumps(delta, indent=1), flush=True)
        return exit_code
    except KeyboardInterrupt:
        return 130
    finally:
        close(lab)
        print(f"CLI starts: {len(ledger(lab))}/{LAUNCH_CAP}", flush=True)


if __name__ == "__main__":
    sys.exit(main())
