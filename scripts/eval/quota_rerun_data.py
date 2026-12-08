"""Export real Hub snapshots and CLI receipts, or recalculate the rerun offline."""
import argparse
import csv
import hashlib
import json
import re
import sqlite3
import statistics
import subprocess
from collections import defaultdict
from pathlib import Path

from quota_capture import jsonfile, labdir, launch_limit
from quota_export import export
from quota_events import event_evidence
from quota_quality import quality as legacy_quality
from rerun_seed import score

STAGES = ("plan", "draft", "review-1", "revise-1", "review-2", "verification")


def read(path):
    return json.loads(path.read_text())


def grade(article, run):
    if run.get("fixed"):
        q = legacy_quality(article, run["size"])
        for key, fact in q["facts"].items():
            fact["seed_error"] = key == "出摊时间"
        q.update(targets=1, fixed=int(q["facts"]["出摊时间"]["status"] == "correct"))
        return q
    return score(article, run["size"], run.get("seed_level", 1))


def csvfile(path, records):
    with path.open("w", newline="") as stream:
        if records:
            writer = csv.DictWriter(stream, fieldnames=records[0])
            writer.writeheader()
            writer.writerows(records)


def collect(lab, dest):
    export(lab, dest, grader=grade)
    env = read(dest / "environment.json")
    env.update(limit=launch_limit(lab))
    economy = (lab / "economy-pair").is_file()
    pattern = "[AEL]-*/call-*" if economy else "[ABC]-*/call-*"
    streams = {int(d.name.removeprefix("call-")): (d/"stdout.jsonl").read_bytes().splitlines()
               for d in lab.glob(pattern)}
    matched = 0
    with (dest/"raw-events.jsonl").open("rb") as journal:
        for row in journal:
            receipt = json.loads(row)
            original = streams[receipt["launch"]][receipt["line"]-1]
            if row.partition(b',"record":')[2] != original+b"}\n":
                raise ValueError("archived event bytes differ from CLI stdout")
            matched += 1
    env["source_line_audit"] = dict(cli_streams=len(streams), byte_identical_events=matched)
    first_build = lab / "swift-build-sandbox.log"
    if first_build.exists():
        env["first_build_sandbox"] = dict(sha256=hashlib.sha256(first_build.read_bytes()).hexdigest(),
                                         diagnostic=[s for s in first_build.read_text().splitlines() if "sandbox_apply" in s][-1:])
    for op in ("build", "test"):
        path = lab / ("swift-" + op + ".log")
        receipt = lab / ("swift-" + op + ".exit")
        if path.exists() and receipt.exists():
            env[op] = dict(exit=int(receipt.read_text()), sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                           summary=[s.strip() for s in path.read_text().splitlines()
                                    if "Build complete!" in s or "Test Suite 'All tests'" in s or "tests, with " in s][-5:])
            if op == "test":
                env[op]["review_denial_fixture"] = [s for s in path.read_text().splitlines()
                    if "testWritingReviewSkipsPlanningAndKeepsVerdictDespiteRefusedTool" in s and "' passed" in s]
    jsonfile(dest / "environment.json", env)
    (dest / "preregistration.md").write_bytes((lab / "preregistration.md").read_bytes())
    if (lab / "paired-allocation.json").exists():
        (dest / "paired-allocation.json").write_bytes((lab / "paired-allocation.json").read_bytes())
    for path in sorted((dest / "runs").glob("*.json")):
        run = read(path)
        source = lab / run["name"]
        task = read(source / "task.json")
        run["brief"] = (source / "seed/brief.md").read_text()
        run["interview"] = (source / "seed/notes/interview.md").read_text()
        run["scope"] = [{k: item.get(k) for k in ("id", "role", "provider", "readScope", "writeScope", "state")}
                        for item in (task.get("plan") or {}).get("items", [])]
        run["verifications"] = [{k: v.get(k) for k in ("id", "command", "actor", "name", "required", "state", "snapshot",
                                                       "snapshotAfter", "exitCode", "startedAt", "endedAt")}
                                for v in task["verifications"]]
        run["hub_reviews"] = task.get("reviews", [])
        if economy:
            project = read(source / "project.json")
            run["project"] = {k: project[k] for k in ("workMode", "reviewRounds", "crossReview")}
            config = task["runtimeConfig"]
            run["runtime_config"] = {k: config[k] for k in ("roles", "enabledRoles", "models", "disabledProviders",
                                                             "allowedFallbacks", "paidProviders", "maxAttempts")}
            self_reviews = read(source / "self-reviews.json")
            for review in run["hub_reviews"]:
                review["selfReview"] = self_reviews[review["attemptID"]]
        run["final_snapshot"] = (task.get("workspace") or {}).get("snapshot")
        run["hub_elapsed_seconds"] = task.get("elapsedSeconds")
        run["hub_created_unix"] = task["createdAt"] + 978307200
        run["hub_updated_unix"] = task["updatedAt"] + 978307200
        workspace = (task.get("workspace") or {}).get("path")
        run["draft_article"] = None
        attempts = {a["id"]: a for a in task["attempts"]}
        run["attempts"] = [{k: a.get(k) for k in ("id", "itemID", "role", "model", "state", "failureKind", "failure",
                                                 "startedAt", "endedAt", "changedPaths", "integratedCommit")}
                           for a in attempts.values()]
        if economy:
            for row in run["attempts"]:
                row["provider"] = attempts[row["id"]]["provider"]
        with sqlite3.connect((source / "db/agent-hub.sqlite3").as_uri()+"?mode=ro", uri=True) as db:
            db.row_factory = sqlite3.Row
            run["hub_events"] = [dict(row) for row in db.execute(
                "SELECT seq, time, kind, attempt_id, detail FROM events WHERE task_id=? AND "
                "(kind IN ('plan.created','attempt.started','attempt.finished','task.completed','task.needs_user',"
                "'verification.started','verification.result') OR kind LIKE 'review.%') ORDER BY seq", (task["id"],))]
        for n in run["stage_launches"]:
            cp = dest / "calls" / f"{n:02}.json"
            call = read(cp)
            attempt = attempts[call["hub"]["id"]]
            if call["stage"] == "draft" and attempt.get("integratedCommit"):
                run["draft_article"] = subprocess.check_output(
                    ["git", "show", attempt["integratedCommit"]+":chapters/01.md"], text=True, cwd=workspace)
            if call["stage"].startswith("review-"):
                round_number = int(call["stage"].split("-")[1])
                review_by_round = {r["round"]: r for r in run["hub_reviews"]}
                head = attempt["workspace"]["baseCommit"]
                base = review_by_round[round_number-1]["snapshot"] if round_number > 1 else run["head"]
                patch = subprocess.check_output(["git","diff","--binary","--full-index","--find-renames","--no-ext-diff",
                                                 "--no-textconv","--no-color","--src-prefix=a/","--dst-prefix=b/",
                                                 base, head, "--"], cwd=workspace).decode()
                order = call.get("before_manual_forwarding", call["prompt"])
                embedded = re.search(r"```diff\n(.*?)\n```", order, re.S)
                full = bool(embedded and embedded[1] == patch)
                full_text = "=== chapters/01.md ===\n" in order
                if economy:
                    article = subprocess.check_output(["git", "show", head+":chapters/01.md"], cwd=workspace)
                    if full_text:
                        if b"=== chapters/01.md ===\n" + article + b"\n" not in call["prompt"].encode():
                            raise ValueError(f"embedded manuscript differs from snapshot for #{n}")
                        body = article
                    else:
                        body = embedded[1].encode() if embedded else b""
                    call["review_evidence"] = dict(kind="full_text" if full_text else "diff" if embedded else "none",
                                                   body_bytes=len(body), body_sha256=hashlib.sha256(body).hexdigest(),
                                                   snapshot_text_bytes=len(article), snapshot_diff_bytes=len(patch.encode()),
                                                   prompt_bytes=len(call["prompt"].encode()),
                                                   full_brief_in_prompt=run["brief"] in call["prompt"],
                                                   full_interview_in_prompt=run["interview"] in call["prompt"])
                if patch and len(patch) <= 48000 and not full and not (economy and full_text):
                    raise ValueError(f"engine diff differs from stored snapshots for #{n}")
                call["snapshot_diff"] = dict(base=base, head=head, bytes=len(patch.encode()), full_match=full,
                                             sha256=hashlib.sha256(patch.encode()).hexdigest(),
                                             sent_to_cli=bool(embedded and embedded[0] in call["prompt"]))
                if economy:
                    call["snapshot_diff"]["text"] = patch
                jsonfile(cp, call)
        jsonfile(path, run)


def metrics(call):
    receipts = call["usage_events"]
    if len(receipts) > 1 and call["provider"] == "codex":
        raise ValueError("expected one Codex turn in a fresh CLI session")
    usage = receipts[-1]["raw"] if receipts else {}
    i, o = usage.get("input_tokens"), usage.get("output_tokens")
    codex = call["provider"] == "codex"
    cache = usage.get("cached_input_tokens" if codex else "cache_read_tokens")
    uncached = i-cache if codex and i is not None and cache is not None else None
    return dict(input=i, output=o, total=i+o if None not in (i, o) else None,
                codex_cache=cache if codex else 0, agy_cache=0 if codex else cache,
                codex_uncached=uncached if codex else 0, uncached=uncached,
                agy_input=0 if codex else i)


def aggregate(parts):
    keys = ("input", "output", "total", "codex_cache", "agy_cache", "codex_uncached", "uncached", "agy_input")
    return {key: sum(row[key] for row in parts) if all(row[key] is not None for row in parts) else None for key in keys}


def derive(dest):
    calls = {c["launch"]: c for path in (dest / "calls").glob("*.json") for c in [read(path)]}
    starts = read(dest / "launches.json")
    assert [r["launch"] for r in starts] == list(range(1, len(starts)+1)) and len(starts) <= 45
    assert {r["launch"] for r in starts if r["stage"] != "probe"} == set(calls)
    runs = [read(p) for p in sorted((dest / "runs").glob("*.json"))]
    assert sorted(n for r in runs for n in r["stage_launches"]) == sorted(calls)
    stages, totals, quality_rows, tools = [], [], [], []
    design = []
    raw_outputs = {}
    raw_by_launch = defaultdict(list)
    with (dest / "raw-events.jsonl").open() as stream:
        for line in stream:
            event = json.loads(line)
            raw_by_launch[event["launch"]].append((event["line"], event["record"]))
            item = event["record"].get("item", {})
            if "aggregated_output" in item:
                raw_outputs[event["launch"], event["line"]] = item["aggregated_output"]
    for n, c in calls.items():
        parsed = event_evidence(raw_by_launch[n], c["provider"])
        for key in ("usage_events", "terminal", "tool_events"):
            if parsed[key] != c[key]:
                raise ValueError(f"source events and {key} differ for #{n}")
    for r in runs:
        prefix = {k: r[k] for k in ("name", "arm", "size", "rep", "cohort")}
        measurements = [calls[n] for n in r["stage_launches"]]
        draft = next((c for c in measurements if c["stage"] == "draft"), None)
        if draft:
            canonical = re.sub(r"managed workspace: [^\n]+", "managed workspace: <managed directory>.", draft["prompt"])
            canonical = re.sub(r"(?i)\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b", "<id>", canonical)
            canonical = hashlib.sha256(canonical.encode()).hexdigest()
        else:
            canonical = None
        forwards = []
        for c in measurements:
            if "before_manual_forwarding" in c:
                manuscript = r["final_article"] if c["stage"] == "review-2" else (r["draft_article"] or r["seed_article"])
                forwards.append(dict(launch=c["launch"], stage=c["stage"], bytes=len(c["prompt"].encode()),
                                     engine_bytes=len(c["before_manual_forwarding"].encode()),
                                     complete_brief=r["brief"] in c["prompt"], complete_interview=r["interview"] in c["prompt"],
                                     complete_manuscript=bool(manuscript and manuscript in c["prompt"]),
                                     explicit_reread="Read all three files in the workspace in full again" in c["prompt"]))
        design.append(dict(**prefix, tree=r["tree"], normalized_draft_sha256=canonical, forwarded=forwards,
                           plan_created=[e["seq"] for e in r["hub_events"] if e["kind"] == "plan.created"],
                           planning_attempts=[a["id"] for a in r["attempts"] if a["itemID"] == "@plan"],
                           changed_paths=sorted({p for a in r["attempts"] for p in a.get("changedPaths", [])})))
        checks = [v for v in r["verifications"] if v["command"] and v["required"] and v["snapshot"] == r["final_snapshot"]]
        verified = bool(checks) and all(v["state"] == "passed" and v["exitCode"] == 0 for v in checks)
        allparts = [metrics(c) for c in measurements]
        for stage in STAGES:
            selected = [c for c in measurements if c["stage"] == stage]
            local = checks if stage == "verification" else []
            stages.append(dict(**prefix, stage=stage, calls=len(selected), **aggregate([metrics(c) for c in selected]),
                               execution=("cli" if selected else "local_check" if local else "not_started"),
                               cli_seconds=sum(c["seconds"] for c in selected), local_checks=len(local),
                               local_seconds=sum(v["endedAt"]-v["startedAt"] for v in local if v["endedAt"] is not None),
                               launches=",".join(str(c["launch"]) for c in selected),
                               exits=",".join(str(c["exit"]) for c in selected) or ",".join(str(v["exitCode"]) for v in local),
                               hub=",".join(c["hub"]["failureKind"] or c["hub"]["state"] for c in selected)
                                   or ",".join(v["state"] for v in local), task_state=r["hub_state"], attention=r["attention"]))
        successful = [c["stage"] for c in measurements if c["hub"]["state"] == "succeeded"]
        verdicts = [rev["verdict"] for rev in r["hub_reviews"]]
        complete = r["hub_state"] == "completed" and verified
        strict = complete and all(s in successful for s in ("review-1", "revise-1", "review-2")) and verdicts[-1:] == ["pass"]
        q = {}
        for version in ("seed", "draft", "final"):
            article = r[version + "_article"]
            q[version] = grade(article, r) if article is not None else None
            if version != "draft" and q[version] != r[version+"_quality"]:
                raise ValueError("archived score differs for " + r["name"])
        last = q["final"] or {}
        improvements = []
        if q["draft"] and q["final"]:
            for key, fact in q["final"]["facts"].items():
                prior = q["draft"]["facts"][key]
                if fact["seed_error"] and prior["status"] != "correct" and fact["status"] == "correct":
                    improvements.append(key)
        totals.append(dict(**prefix, calls=len(measurements), **aggregate(allparts), cli_seconds=sum(c["seconds"] for c in measurements),
                           state=r["hub_state"], attention=r["attention"], verified=verified, full_loop=strict, verdicts=",".join(verdicts),
                           route=",".join(c["stage"] for c in measurements),
                           draft_fixed=(q["draft"] or {}).get("fixed"), fixed=last.get("fixed"), targets=last.get("targets"),
                           new_wrong=last.get("new_wrong"), missing=last.get("missing"), han=last.get("han"), subtitle_wrappers=last.get("subtitle_wrappers"),
                           fixes_after_review=",".join(improvements)))
        if q["final"]:
            for key, fact in q["final"]["facts"].items():
                quality_rows.append(dict(run=r["name"], fact=key, seed_error=fact["seed_error"],
                                         seed=q["seed"]["facts"][key]["status"], draft=q["draft"]["facts"][key]["status"] if q["draft"] else None,
                                         final=fact["status"]))
        for c in measurements:
            versions = {"brief.md": [r["brief"]], "notes/interview.md": [r["interview"]],
                        "chapters/01.md": [r["seed_article"], r["draft_article"], r["final_article"]]}
            for event in c["tool_events"]:
                info = event.get("parameters") or {}
                failed = event["status"].lower() in ("error", "failed", "canceled", "cancelled", "declined") or event.get("exit_code") not in (0, None)
                detail = json.dumps(event.get("error"), ensure_ascii=False) + " " + event.get("output_excerpt", "")
                denied = bool(failed and re.search(r"permission denied|operation not permitted|permission check failed|deny rule|not allowed by|denied by", detail, re.I))
                arguments = event.get("command") or json.dumps(info or event.get("changes") or {}, ensure_ascii=False)
                paths = [name for name in versions if name in arguments]
                full = []
                output = raw_outputs.get((c["launch"], event["line"]), "")
                unnumbered = re.sub(r"(?m)^\s*\d+\t", "", output)
                for name, variants in versions.items():
                    if any(text and (text.strip() in output or text.strip() in unnumbered) for text in variants):
                        full.append(name)
                if not failed and event["type"] == "read_file" and info.get("StartLine", 1) <= 1:
                    size = re.search(r"(\d+) lines?,\s*(\d+) bytes?", event.get("output_excerpt", ""))
                    for name in paths:
                        if name == "chapters/01.md" and c["stage"].startswith("review-"):
                            known = [r["draft_article"] if c["stage"] == "review-1" else r["final_article"]]
                        else:
                            known = versions[name]
                        if size and any(t and len(t.encode()) == int(size[2])
                                        and (info.get("EndLine") or len(t.splitlines())) >= len(t.splitlines()) for t in known):
                            full.append(name)
                tools.append(dict(run=r["name"], stage=c["stage"], launch=c["launch"], line=event["line"], tool=event["type"],
                                  status=event["status"], exit=event.get("exit_code"), denied=denied, path=info.get("Path"),
                                  first=info.get("StartLine"), last=info.get("EndLine"),
                                  paths_in_arguments=",".join(paths), full_read_evidence=",".join(sorted(set(full))), arguments=arguments,
                                  excerpt=event.get("output_excerpt", "")[:400]))
    displayed = [dict(r) for r in stages]
    for row in displayed:
        if row["execution"] == "not_started":
            row.update({key: None for key in aggregate([])})
    for path, table in (("stages.csv", displayed), ("totals.csv", totals), ("quality.csv", quality_rows), ("tools.csv", tools)):
        csvfile(dest/path, table)
    jsonfile(dest / "design-checks.json", design)
    groups = defaultdict(list)
    for row in stages + totals:
        if row["cohort"] != "formal":
            continue
        groups[row["arm"], row["size"], row.get("stage", "total")].append(row)
    estimates = [[], []]
    for (arm, size, stage), sample in sorted(groups.items()):
        reached = [r for r in sample if r["calls"] or r.get("local_checks")]
        for dest_rows, subset in zip(estimates, (sample, reached)):
            if not subset:
                continue
            record = dict(arm=arm, size=size, stage=stage, n=len(subset), reached=len(reached))
            for field in ("calls","input","output","total","codex_cache","agy_cache","codex_uncached","uncached","agy_input","cli_seconds",
                          "fixed","new_wrong","missing","han","subtitle_wrappers"):
                values = [r.get(field) for r in subset]
                for label, op in (("mean", statistics.mean), ("min", min), ("max", max)):
                    record[field+"_"+label] = op(values) if None not in values else None
            dest_rows.append(record)
    summaries, reached_summaries = estimates
    csvfile(dest / "replicates.csv", summaries)
    csvfile(dest / "reached.csv", reached_summaries)
    comparisons = []
    for base in ("C", "A"):
        for stage in ("total", *STAGES):
            pool = {r["arm"]: r for r in summaries if r["stage"] == stage and r["size"] == "long"}
            if "B" not in pool or base not in pool:
                continue
            for field in ("total", "codex_uncached", "uncached", "agy_input", "calls", "cli_seconds"):
                left, right = pool["B"][field+"_mean"], pool[base][field+"_mean"]
                difference = left-right if None not in (left, right) else None
                comparisons.append(dict(comparison="B-"+base, stage=stage, metric=field, B=left, reference=right,
                                        delta=difference, pct=100*difference/right if difference is not None and right else None))
    csvfile(dest / "comparisons.csv", comparisons)
    # Natural tasks may follow different numbers of stages. Also report like routes.
    strata = []
    long_runs = [r for r in totals if r["cohort"] == "formal" and r["size"] == "long" and r["verified"] and r["state"] == "completed"]
    for route in sorted({r["route"] for r in long_runs if r["arm"] in ("B", "C")}):
        b, c = ([r for r in long_runs if r["arm"] == arm and r["route"] == route] for arm in ("B", "C"))
        for key in ("total", "codex_uncached", "agy_input", "uncached"):
            bm, cm = (statistics.mean(r[key] for r in grp) if grp and all(r[key] is not None for r in grp) else None for grp in (b, c))
            diff = bm-cm if None not in (bm, cm) else None
            strata.append(dict(route=route, metric=key, n_B=len(b), n_C=len(c), B=bm, C=cm, delta=diff, pct=100*diff/cm if diff is not None and cm else None))
    csvfile(dest / "same-steps.csv", strata)
    paired = []
    for stage in ("total", "revise-1", "review-2"):
        pair = {r["arm"]: r for r in (totals if stage == "total" else stages)
                if r["cohort"] == "paired" and r.get("stage", "total") == stage and r["calls"]}
        if pair.keys() != {"B", "C"}:
            continue
        for key in ("total", "input", "output", "codex_uncached", "uncached", "agy_input", "agy_cache", "cli_seconds"):
            b, c = pair["B"][key], pair["C"][key]
            diff = b-c if None not in (b, c) else None
            paired.append(dict(stage=stage, metric=key, B=b, C=c, delta=diff, pct=100*diff/c if c and diff is not None else None))
    csvfile(dest / "paired-comparison.csv", paired)
    return totals


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("export", "recompute"))
    parser.add_argument("paths", type=Path, nargs="+")
    args = parser.parse_args()
    if len(args.paths) != (2 if args.action == "export" else 1):
        parser.error("expected export LAB DEST or recompute DEST")
    dest = args.paths[-1]
    if args.action == "export":
        collect(labdir(args.paths[0]), dest)
    for row in derive(dest):
        print(row["name"], row["calls"], row["total"], row["state"], row["verdicts"], row["fixed"], row["targets"])
