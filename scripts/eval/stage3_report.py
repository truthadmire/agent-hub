"""Export Stage 3 costs, snapshot scores and review evidence without model calls."""
import argparse
import json
import re
import shlex
import subprocess
from pathlib import Path

from quota_capture import jsonfile, labdir
from stage2_report import call_receipt, ledger, read
from stage2_run import PERMISSION_DENIAL
from stage3_common import (CHECK, DEFAULT_OUTPUT, PLAN, REFERENCES, SCORER, command_state,
                           git, scorer_hashes, snapshot_score, verified_commit)


def write_json(directory, name, value):
    pending = directory / (name + ".pending")
    jsonfile(pending, value)
    pending.replace(directory / name)


def quality(lab, repo, commit):
    if not commit:
        return None
    tree = verified_commit(repo, commit)
    target = lab / "scores" / (tree + ".json")
    target.parent.mkdir(exist_ok=True)
    value = read(target)
    if value is None:
        try:
            value = snapshot_score(repo, commit)
        except (subprocess.SubprocessError, ValueError) as error:
            # Keep infrastructure failures distinct from a zero-scoring tree.
            return {"commit": commit, "tree": tree, "score_error": type(error).__name__}
        write_json(target.parent, target.name, value)
    return dict(value, commit=commit, tree=tree)


def delta(before, after):
    if not before or not after or "reports" not in before or "reports" not in after:
        return None
    return {
        "reports_recovered": [key for key in before["reports"] if not before["reports"][key] and after["reports"][key]],
        "reports_lost": [key for key in before["reports"] if before["reports"][key] and not after["reports"][key]],
        "controls_broken": [key for key in before["controls"] if before["controls"][key] and not after["controls"][key]],
    }


def stage_label(row, attempt, input_info):
    stage = row["stage"]
    if stage == "plan":
        return "planning"
    if stage.startswith("review-"):
        return "review"
    if stage.startswith("revise-"):
        return "finalization" if input_info["reviewer_revises"] else "revision"
    if stage == "repair" or (attempt or {}).get("itemID", "").startswith("repair-"):
        return "repair"
    return "author"


def source_evidence(order, repo, commit):
    result = {}
    for path in REFERENCES:
        try:
            content = git(repo, "show", f"{commit}:{path}", binary=True).decode()
        except (subprocess.CalledProcessError, UnicodeError):
            result[path] = None
            continue
        result[path] = any(f"=== {path}{suffix} ===\n{content}\n" in order
                           for suffix in (" (reference)", ""))
    return result


def command_read_paths(command):
    try:
        args = shlex.split(command, comments=False)
    except ValueError:
        return set()
    if len(args) >= 3 and Path(args[0]).name in {"zsh", "sh", "bash"} and "c" in args[1]:
        return command_read_paths(args[2])
    if not args or Path(args[0]).name not in {"cat", "sed", "rg", "grep", "head", "tail", "nl", "awk", "cut"}:
        return set()
    return set(args[1:])


def tool_read_paths(tool, cwd, known):
    if tool["type"] == "command_execution":
        paths = command_read_paths(tool.get("command") or "")
    elif tool["type"] in {"read_file", "view_file", "open_file", "read"}:
        args = tool.get("parameters") or tool.get("arguments") or {}
        if isinstance(args, dict):
            paths = {value for name, value in args.items()
                     if "path" in name.lower() and isinstance(value, str)}
        else:
            paths = set()
    else:
        paths = set()
    result = set()
    for raw in paths:
        path = (Path(cwd) / raw).resolve()
        if path.is_relative_to(Path(cwd).resolve()):
            relative = path.relative_to(Path(cwd).resolve()).as_posix()
            if relative in known:
                result.add(relative)
    return result


def review_evidence(repo, receipt, task, commit, baseline, meta):
    order = receipt["order"] or ""
    check_line = next((line for line in order.splitlines()
                       if line.startswith("Project checks on this version, run by Agent Hub: ")), None)
    review = next((r for r in task.get("reviews", []) or []
                   if r.get("attemptID") == (receipt["hub_attempt"] or {}).get("id")), None)
    if review and review["round"] > 1:
        baseline = next((r["snapshot"] for r in task["reviews"] if r["round"] == review["round"] - 1), baseline)
    elif receipt["stage"].startswith("review-") and receipt["stage"] != "review-1":
        number = int(receipt["stage"].split("-")[-1])
        baseline = next((r["snapshot"] for r in task.get("reviews", []) or [] if r["round"] == number - 1), baseline)
    changed, outside = [], []
    if commit:
        known = set(git(repo, "ls-tree", "-r", "-z", "--name-only", commit, binary=True).decode().split("\0"))
        changed = sorted(filter(None, git(repo, "diff", "--name-only", "--no-renames", "-z",
                                          baseline, commit, binary=True).decode().split("\0")))
        for tool in receipt["tool_events"]:
            if (tool.get("status") not in {"ERROR", "CANCELED", "CANCELLED", "failed"}
                    and tool.get("exit_code") in {None, 0} and not tool.get("error") and meta.get("cwd")):
                paths = tool_read_paths(tool, meta["cwd"], known) - set(changed)
                if paths:
                    outside.append(dict(line=tool["line"], paths=sorted(paths)))
    denied = [tool for tool in receipt["tool_events"]
              if PERMISSION_DENIAL.search(str(tool.get("error", "")) + " " + tool.get("output_excerpt", ""))
              or tool.get("exit_code") == 126 or re.search(
                  r"denied|reject", str(tool.get("status", "")), re.IGNORECASE)]
    return {
        "issues": [issue for issue in (review or {}).get("issues", []) if issue["severity"] in {"must", "should"}],
        "embedded_sources": source_evidence(order, repo, commit) if commit else None,
        "check_result_embedded": check_line is not None,
        "check_result_line": check_line,
        "check_state_at_review": command_state(task, commit),
        "diff_base": baseline,
        "diff_paths": changed,
        "opened_outside_diff": bool(outside),
        "outside_diff_reads": outside,
        "denied_tools": denied,
    }


def raw_stream(folder, receipt):
    for name in ("stdout.jsonl", "stderr.txt"):
        path = folder / name
        if not path.is_file():
            continue
        for line, raw in enumerate(path.read_bytes().splitlines(), 1):
            decoded = raw.decode(errors="replace")
            try:
                record = json.loads(decoded) if name == "stdout.jsonl" else decoded
            except ValueError:
                record = decoded
            yield dict(launch=receipt["launch"], run=receipt["run"], stream=name, line=line, record=record)


def run_receipts(lab, spec, unit, rows, rates, outcome):
    run = lab / spec["id"]
    repo = run / "seed"
    info = read(run / "input.json", {})
    task = read(run / "task.json", {})
    hub_events = read(run / "hub-events.json", [])
    delivery = read(run / "delivery.json")
    start_commit = (info.get("start") or {}).get("commit", info.get("baseline"))
    final_commit = (task.get("workspace") or {}).get("snapshot")
    start = quality(lab, repo, start_commit)
    final = quality(lab, repo, final_commit)
    calls, raw, stages = [], [], []
    previous = start
    for row in rows:
        receipt, _ = call_receipt(lab, row, task, rates, source_paths=())
        folder = run / f'call-{row["launch"]:02}'
        meta = read(folder / "meta.json", {})
        attempt = receipt["hub_attempt"] or {}
        label = stage_label(row, attempt, info)
        receipt["phase"] = label
        receipt["item_id"] = attempt.get("itemID")
        snapshot = meta.get("input_commit")
        # An integrated commit is recorded by the Hub after it applies the diff.
        # Reviews and plans do not change the integrated source tree.
        after_commit = attempt.get("integratedCommit") or snapshot
        if label == "review":
            receipt["review"] = review_evidence(repo, receipt, task, snapshot, info["baseline"], meta)
        after = quality(lab, repo, after_commit)
        stages.append(dict(launch=row["launch"], phase=label, item_id=attempt.get("itemID"),
                           attempt_state=attempt.get("state"), input=quality(lab, repo, snapshot),
                           after=after, integration_recorded=bool(attempt.get("integratedCommit")),
                           change=delta(previous, after), visible_check=command_state(task, after_commit)))
        if after is not None:
            previous = after
        calls.append(receipt)
        raw.extend(raw_stream(folder, receipt))
    plan_items = (task.get("plan") or {}).get("items", [])
    implementation = [item for item in plan_items if item["id"] != "archived-draft"
                      and not item["id"].startswith(("repair-", "review-", "revise-"))]
    planning = None
    if unit["id"] == "K4":
        planning = {
            "launches": [{"launch": call["launch"], "usage": call["usage"]}
                         for call in calls if call["phase"] == "planning"],
            "items": implementation,
            "item_count": len(implementation),
            "integration_conflicts": [event for event in hub_events if event["kind"] == "task.needs_user"
                                      and task.get("attentionReason") == "merge_conflict"],
            "conflict_at_close": task.get("attentionReason") == "merge_conflict",
        }
    expected_start = (info.get("start") or {}).get("check_state")
    return dict(name=spec["id"], unit=unit["id"], status=outcome, input=info, delivery=delivery,
                hub_state=task.get("state"), attention=task.get("attentionReason"), hub_summary=task.get("summary"),
                pair_from=spec["pair"], pair_start_check_state=expected_start,
                verified_pair_tree=(run / "verified-tree.txt").read_text() if (run / "verified-tree.txt").is_file() else None,
                start=start, stages=stages, final=final, start_to_final=delta(start, final),
                verification=[check for check in task.get("verifications", []) if check.get("command") == CHECK],
                final_visible_check=command_state(task, final_commit),
                repair_rounds=task.get("repairCount"), planning=planning, hub_events=hub_events,
                reviews=task.get("reviews") or [], calls=[call["launch"] for call in calls]), calls, raw


def export(lab, output):
    plan = read(lab / PLAN.name)
    if not plan or plan["scorer_sha256"] != scorer_hashes():
        raise ValueError("missing Stage 3 registration or mismatched scorer")
    rates = read(lab / "rates.json")
    status = read(lab / "status.json", {})
    launches = ledger(lab)
    runs, raw, tools = [], [], []
    by_provider = {"codex": [], "agy": []}
    for unit in plan["units"]:
        for spec in unit["runs"]:
            rows = [row for row in launches if row["run"] == spec["id"]]
            run, receipts, stream = run_receipts(lab, spec, unit, rows, rates,
                                                status.get("runs", {}).get(spec["id"], "pending"))
            runs.append(run)
            raw.extend(stream)
            for call in receipts:
                by_provider[call["provider"]].append(call)
                tools.extend(dict(launch=call["launch"], run=call["run"], provider=call["provider"], **tool)
                             for tool in call["tool_events"])
    output.mkdir(parents=True, exist_ok=True)
    values = {
        "plan.json": plan, "rates.json": rates, "status.json": status, "launches.json": launches,
        "registration.json": read(lab / "registration.json"), "engine-build.json": read(lab / "engine-build.json"),
        "runs.json": runs, "usage-codex.json": by_provider["codex"], "usage-agy.json": by_provider["agy"],
        "tools.json": tools, "report-locations.json": read(SCORER / "locations.json"),
    }
    for name, value in values.items():
        write_json(output, name, value)
    pending = output / "raw-events.jsonl.pending"
    with pending.open("w") as stream:
        for record in sorted(raw, key=lambda row: (row["launch"], row["stream"] != "stdout.jsonl", row["line"])):
            stream.write(json.dumps(record, ensure_ascii=False) + "\n")
    pending.replace(output / "raw-events.jsonl")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lab")
    parser.add_argument("output", type=Path, nargs="?")
    args = parser.parse_args()
    lab = labdir(args.lab)
    simulated = read(lab / "registration.json", {}).get("simulated")
    output = (args.output or (lab / "export" if simulated else DEFAULT_OUTPUT)).resolve()
    if simulated and output == DEFAULT_OUTPUT:
        parser.error("dry-run results must use a separate output directory")
    export(lab, output)
    print(output)
