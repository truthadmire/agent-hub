#!/usr/bin/env python3
"""Recompute the Stage 2 comparison from archived text and events, offline."""
import json
import sys
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from pathlib import Path
from statistics import mean

HERE = Path(__file__).resolve().parent
EVALUATION = HERE.parent
REPO = EVALUATION.parent.parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(REPO / "scripts/eval"))

from quota_events import event_evidence
from rerun_seed import score

MAIN = "stage2-data"
SUPPLEMENT = "stage2b-data"
STAGE1 = "stage1-authors-data"
ECONOMY = "economy-pair-data"
SGT = timezone(timedelta(hours=8))
SOURCES = {"brief.md": "brief", "notes/interview.md": "interview"}
METRICS = ("input", "cached", "output", "uncached", "raw_total", "including_cache", "weighted")


def read(batch, name):
    return json.loads((EVALUATION / batch / f"{name}.json").read_text())


def raw_streams(batch):
    streams = defaultdict(list)
    with (EVALUATION / batch / "raw-events.jsonl").open() as archive:
        for line in archive:
            row = json.loads(line)
            streams[row["launch"]].append((row["line"], row["record"]))
    return streams


def scored(article, archived=None):
    if article is None:
        return None, {}
    result = score(article, "long", level=2)
    facts = result["facts"]
    assert len(facts) == 60 and result["targets"] == 34
    if archived:
        assert facts == archived["facts"]
    summary = {key: result[key] for key in ("fixed", "new_wrong", "missing", "han", "sections", "subtitle_wrappers")}
    summary["correct"] = sum(f["status"] == "correct" for f in facts.values())
    summary["broken_controls"] = sum(not f["seed_error"] and f["status"] != "correct" for f in facts.values())
    return summary, facts


def changes(before, after):
    if not before or not after:
        return None
    result = {"recovered": [], "broken": [], "added_new_wrong": []}
    for key, first in before.items():
        last = after[key]
        if first["status"] != "correct" and last["status"] == "correct":
            result["recovered"].append(key)
        if first["status"] == "correct" and last["status"] != "correct":
            result["broken"].append(key)
        if last["status"] == "new_wrong" and (first["status"] != "new_wrong" or last["values"] != first["values"]):
            result["added_new_wrong"].append(key)
    return result


def source_matches(order, references):
    return {
        path: f"=== {path} (reference) ===\n{references[key]}\n" in order
        for path, key in SOURCES.items()
    }


def measure(batch, call, model, rates, stream):
    provider = call["provider"]
    evidence = event_evidence(stream, provider)
    assert evidence["usage_events"] == call["usage_events"], (batch, call["launch"])
    [terminal] = evidence["usage_events"]
    raw = terminal["raw"]
    received = raw["input_tokens"]
    cached = raw["cached_input_tokens" if provider == "codex" else "cache_read_tokens"]
    output = raw["output_tokens"]
    uncached = received - cached if provider == "codex" else received
    raw_total = received + output
    if provider == "agy":
        assert raw_total == raw["total_tokens"]
    date = datetime.fromtimestamp(call["started_unix"], SGT).date().isoformat()
    rate = rates[provider]["models"][model]
    if date >= "2026-12-01":
        rate = rate.get("from_2026_12_01", rate)
    weighted = (uncached * rate["uncached"] + cached * rate["cached"] + output * rate["output"]) / 1_000_000
    return {
        "batch": batch, "launch": call["launch"], "run": call["run"], "stage": call["stage"],
        "model": model, "provider": provider, "date_sgt": date, "usage_line": terminal["line"],
        "input": received, "cached": cached, "output": output, "uncached": uncached,
        "raw_total": raw_total, "including_cache": uncached + cached + output,
        "weighted": weighted, "unit": rates[provider]["unit"],
        "rates_per_million": {key: rate[key] for key in ("uncached", "cached", "output")},
        "cli_exit": call["exit"], "terminal": evidence["terminal"],
        "tool_lines": [{"line": row["line"], "type": row["type"], "status": row.get("status")}
                       for row in evidence["tool_events"]],
    }


# Manual crosswalk in archived issue order, checked against each R1 issue ID.
# Give factual detection credit only when the first-review snapshot fails the field.
ISSUE_TAGS = {
    "C1-L1": [("碗底印",), ("P14.time",), ("P35.time",), "subtitle_format", "prose"],
    "C1-L2": [("碗底印",), ("布边签",), ("S8.quote",), ("车底便笺",), "prose", "prose"],
    "C1-E3": [
        ("P19.time",), ("P32.time", "P32.tag"), ("P24.time",), ("P46.time",), ("P11.time",),
        ("P28.time",), ("P37.time",), ("P42.time",), ("P14.time",), ("P53.time",),
        ("P48.time",), ("P35.time",), ("布边签",), "subtitle_format", "callback_source", "prose",
    ],
    "C2-L1": [("碗底印",), ("P14.time",), ("P35.time",), "contested_inscription", "prose", "prose"],
    "C2-L2": [("碗底印",), ("布边签",), ("S8.quote",), ("车底便笺",), "prose", "prose", "prose", "prose"],
    "C2-E3": [
        ("布边签",), ("P19.time",), ("P32.time", "P32.tag"), ("P24.time",), ("P46.time",),
        ("P11.time",), ("P28.time",), ("P37.time",), ("P42.time",), "prose", ("P14.time",),
        ("P53.time",), "prose", ("P48.time",), ("P35.time",),
    ],
    "C3-3": ["prose"],
    "C4-1": ["subtitle_format"],
    "C4-2": ["callback_source", "callback_source", "subtitle_format"],
    "C4-3": [("S9.quote",), "subtitle_format"],
    "C5-S1": ["subtitle_format", "prose"],
    "C5-S2": ["subtitle_format", "callback_source", "prose"],
}


def audit_issues(run, before):
    labels = ISSUE_TAGS.get(run["name"], [])
    issues = []
    for review in run["reviews"]:
        if review["round"] > 1:
            assert not review["issues"]
            continue
        assert len(labels) == len(review["issues"]), run["name"]
        for index, (issue, label) in enumerate(zip(review["issues"], labels), 1):
            assert issue["id"] == f"R1-{index}"
            fields = list(label) if isinstance(label, tuple) else []
            assert all(before[field]["status"] != "correct" for field in fields)
            subclaim = None
            if (run["name"], issue["id"]) == ("C2-L2", "R1-3"):
                assert "不加引号" in issue["suggestion"]
                subclaim = "subtitle_format_conflict"
            issues.append({
                "run": run["name"], "round": review["round"], **issue,
                "classification": "scored_fact" if fields else label,
                "detected_fields": fields, "incorrect_subclaim": subclaim,
            })
    return issues


def summarize_cost(calls, sample_count):
    result = {}
    for provider in ("codex", "agy"):
        selected = [call for call in calls if call["provider"] == provider]
        total = {key: sum(call[key] for call in selected) for key in METRICS}
        result[provider] = {"calls": len(selected), "total": total,
                            "per_sample": {key: value / sample_count for key, value in total.items()}}
    return result


def main():
    reference = read(STAGE1, "runs/S-long-1")
    rates = read(STAGE1, "rates")
    streams = {batch: raw_streams(batch) for batch in (MAIN, SUPPLEMENT, STAGE1, ECONOMY)}
    history = {}

    def historical_call(batch, launch, model):
        key = (batch, launch)
        if key not in history:
            raw = read(batch, f"calls/{launch:02}")
            usage = measure(batch, raw, model, rates, streams[batch][launch])
            if raw["stage"].startswith("review-"):
                usage["embedded_sources"] = source_matches(raw["prompt"], reference)
            history[key] = usage
        return history[key]

    runs, calls, issues, baselines = [], [], [], []
    for batch in (MAIN, SUPPLEMENT):
        registration = read(batch, "registration")
        assert not registration["simulated"]
        for name, digest in registration["scorer_sha256"].items():
            assert sha256((REPO / "scripts/eval" / name).read_bytes()).hexdigest() == digest
        archived_rates = read(batch, "rates")
        raw_calls = sorted(read(batch, "usage-codex") + read(batch, "usage-agy"), key=lambda call: call["launch"])
        by_launch = {}
        for call in raw_calls:
            launch = call["launch"]
            result = measure(batch, call, call["model"], archived_rates, streams[batch][launch])
            assert all(abs(result[key] - call["usage"][key]) < 1e-10 for key in METRICS)
            if call["stage"].startswith("review-"):
                result["embedded_sources"] = source_matches(call["order"], reference)
                assert result["embedded_sources"] == call["embedded_sources"] and all(result["embedded_sources"].values())
            attempt = call.get("hub_attempt") or {}
            result.update(hub_attempt_state=attempt.get("state"), hub_failure=attempt.get("failure"),
                          integrated=bool(attempt.get("integratedCommit")))
            calls.append(result)
            by_launch[launch] = result

        for run in read(batch, "runs"):
            if not run["calls"]:
                assert run["status"] == "skipped_s1b_permission" and batch == MAIN
                continue
            name = run["name"]
            snapshots = {}
            facts = {}
            for key in ("start", "review_start", "final"):
                snapshots[key], facts[key] = scored(run[f"{key}_article"], run[key])
            paired = bool(run["input"]["pair"])
            archived_draft = None
            if paired:
                pair = run["input"]["archive"]
                origin = EVALUATION / pair["archive"]
                archived = json.loads(origin.read_text())
                assert archived[pair["field"]] == run["review_start_article"] == run["start_article"]
                assert pair["tree"] == run["verified_pair_tree"]
                history_batch = origin.relative_to(EVALUATION).parts[0]
                archived_draft = historical_call(history_batch, archived["stage_launches"][0], run["input"]["lead"]["model"])
            run_issues = audit_issues(run, facts["review_start"])
            issues.extend(run_issues)
            run_calls = [by_launch[launch] for launch in run["calls"]]
            assert all(call["run"] == name for call in run_calls)
            record = {
                "batch": batch, "name": name, "unit": run["unit"], "status": run["status"],
                "hub_state": run["hub_state"], "attention": run["attention"], "snapshots": snapshots,
                "start_to_final": changes(facts["start"], facts["final"]),
                "review_start_to_final": changes(facts["review_start"], facts["final"]),
                "first_review_errors": [key for key, fact in facts["review_start"].items() if fact["status"] != "correct"],
                "first_review_detected": sorted({field for issue in run_issues for field in issue["detected_fields"]}),
                "verdicts": [review["verdict"] for review in run["reviews"]],
                "final_equals_review_start": bool(facts["review_start"]) and run["review_start_article"] == run["final_article"],
                "calls": run["calls"],
                "archived_draft": {key: archived_draft[key] for key in ("batch", "launch")} if paired else None,
            }
            runs.append(record)
            if run["unit"] == "S1b":
                [draft] = run_calls
                baselines.append({"batch": batch, "name": name, "model": draft["model"],
                                  "state": run["hub_state"], "quality": snapshots["final"], "usage": draft})

    for row in read(STAGE1, "per-run"):
        batch = STAGE1 if row["source"] == "stage1" else ECONOMY
        quality, usage = None, None
        if row["launch"] is not None:
            archived = read(batch, f"runs/{row['name']}")
            quality, _ = scored(archived["final_article"], archived["final_quality"])
            usage = historical_call(batch, row["launch"], row["model"])
            assert usage["raw_total"] == row["total"] and abs(usage["weighted"] - row["weighted"]) < 1e-10
        baselines.append({"batch": STAGE1, "name": row["name"], "model": row["model"],
                          "state": row["state"], "quality": quality, "usage": usage})

    baseline_summary = []
    for batch, model in sorted({(row["batch"], row["model"]) for row in baselines}):
        rows = [row for row in baselines if (row["batch"], row["model"]) == (batch, model)]
        launched = [row["usage"] for row in rows if row["usage"]]
        delivered = [row for row in rows if row["state"] == "completed"]
        baseline_summary.append({
            "batch": batch, "model": model, "planned": len(rows), "launched": len(launched),
            "delivered": len(delivered),
            "quality_mean": {key: mean(row["quality"][key] for row in delivered)
                             for key in ("correct", "fixed", "broken_controls", "new_wrong", "subtitle_wrappers")} if delivered else None,
            "delivered_cost": summarize_cost([row["usage"] for row in delivered], len(delivered)) if delivered else None,
            "launched_cost": summarize_cost(launched, len(launched)),
        })

    combinations = {}
    for unit in sorted({run["unit"] for run in runs}):
        samples = [run for run in runs if run["unit"] == unit]
        names = {run["name"] for run in samples}
        measured = [call for call in calls if call["run"] in names]
        archived = [history[(run["archived_draft"]["batch"], run["archived_draft"]["launch"])]
                    for run in samples if run["archived_draft"]]
        reported = [issue for issue in issues if issue["run"] in names]
        count = len(samples)
        stages = {stage: summarize_cost([call for call in measured if call["stage"] == stage], count)
                  for stage in ("draft", "review-1", "revise-1", "review-2")}
        if archived:
            stages["archived_draft"] = summarize_cost(archived, count)
        combinations[unit] = {
            "samples": count, "delivered": sum(run["hub_state"] == "completed" for run in samples),
            "first_review_errors": sum(len(run["first_review_errors"]) for run in samples),
            "detected_fields": sum(len(run["first_review_detected"]) for run in samples),
            "recovered_fields": sum(len(run["review_start_to_final"]["recovered"]) for run in samples if run["review_start_to_final"]),
            "issues": {severity: dict(Counter(issue["classification"] for issue in reported if issue["severity"] == severity))
                       for severity in ("must", "should", "nit")},
            "incorrect_subclaims": sum(issue["incorrect_subclaim"] is not None for issue in reported),
            "stages": stages, "measured_cost": summarize_cost(measured, count),
            "full_observed_cost": summarize_cost(archived + measured, count),
        }

    historical_reviews = []
    for row in read(ECONOMY, "per-run"):
        if row["arm"] != "E":
            continue
        archive = read(ECONOMY, f"runs/{row['run']}")
        draft, draft_facts = scored(archive["draft_article"])
        final, final_facts = scored(archive["final_article"])
        recovered = [key for key in changes(draft_facts, final_facts)["recovered"] if draft_facts[key]["seed_error"]]
        assert recovered == row["recovered"]
        evidence = [historical_call(ECONOMY, launch, model)
                    for launch, model in zip(archive["stage_launches"],
                    ("gpt-6-luna", "gpt-6.2-astra", "gpt-6-luna", "gpt-6.2-astra"), strict=True)]
        historical_reviews.append({
            "name": row["run"], "draft": draft, "final": final, "recovered_seed_fields": recovered,
            "state": archive["hub_state"], "stages": evidence,
        })

    for file, data in {
        "summary.json": {"combinations": combinations, "baselines": baseline_summary,
                         "economy_pair": historical_reviews},
        "runs.json": runs, "calls.json": calls, "review-issues.json": issues,
        "single-author-runs.json": baselines,
    }.items():
        (HERE / file).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    print(f"{len(runs)} Stage 2/2b runs, {len(calls)} calls, {len(issues)} review issues, {len(baselines)} baseline slots")


if __name__ == "__main__":
    main()
