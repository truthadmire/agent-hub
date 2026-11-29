"""Export partial or complete Stage 2 receipts without making model calls."""
import argparse
import fcntl
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path

from quota_capture import jsonfile, labdir
from quota_events import event_evidence, events
from quota_run import REPO
from rerun_seed import score

DEFAULT_OUTPUT = REPO / "docs/evaluation/stage2-data"
SOURCES = ("brief.md", "notes/interview.md")
SGT = timezone(timedelta(hours=8))


def read(path, default=None):
    return json.loads(path.read_text()) if path.is_file() else default


def ledger(lab):
    with (lab / "launches.jsonl").open() as file:
        fcntl.flock(file, fcntl.LOCK_SH)
        return [json.loads(line) for line in file]


def tokens(receipts, provider, rate, unit):
    result = dict(input=None, cached=None, output=None, uncached=None, raw_total=None,
                  including_cache=None, weighted=None, unit=unit)
    if len(receipts) != 1:
        return result
    raw = receipts[0]["raw"]
    i, c, o = (raw.get(key) for key in ("input_tokens",
                "cached_input_tokens" if provider == "codex" else "cache_read_tokens", "output_tokens"))
    if not all(type(n) is int and n >= 0 for n in (i, c, o)) or (provider == "codex" and c > i):
        return result
    uncached = i - c if provider == "codex" else i
    return dict(input=i, cached=c, output=o, uncached=uncached, raw_total=i+o,
                including_cache=uncached+c+o,
                weighted=(uncached*rate["uncached"]+c*rate["cached"]+o*rate["output"])/1_000_000,
                unit=unit)


def embedded_sources(order, source, paths=SOURCES):
    if order is None:
        return None
    return {p: f"=== {p} (reference) ===\n{(source / p).read_text()}\n" in order for p in paths}


def score_article(article):
    if article is None:
        return None
    result = score(article, "long", level=2)
    facts = result["facts"]
    result["correct"] = sum(f["status"] == "correct" for f in facts.values())
    result["total"] = len(facts)
    result["broken_controls"] = sum(not f["seed_error"] and f["status"] != "correct" for f in facts.values())
    return result


def changes(before, after):
    if before is None or after is None:
        return None
    recovered, new_wrong, broken = [], [], []
    for key, first in before["facts"].items():
        last = after["facts"][key]
        if first["status"] != "correct" and last["status"] == "correct":
            recovered.append(key)
        if last["status"] == "new_wrong" and (first["status"] != "new_wrong" or first["values"] != last["values"]):
            new_wrong.append(key)
        if first["status"] == "correct" and last["status"] != "correct":
            broken.append(key)
    return {k: len(v) for k, v in (("recovered", recovered), ("new_wrong", new_wrong), ("broken", broken))} | {
        "recovered_fields": recovered, "new_wrong_fields": new_wrong, "broken_fields": broken}


def file_text(path):
    return path.read_text(errors="replace") if path.is_file() else None


def call_receipt(lab, row, task, rates, source_paths=SOURCES):
    run = lab / row["run"]
    folder = run / f"call-{row['launch']:02}"
    meta = read(folder / "meta.json", {})
    path = folder / "stdout.jsonl"
    stream = [(line, obj) for line, obj in events(path) if isinstance(obj, dict)]
    # Derive the receipts and their raw provenance from the same read, including
    # exports made while a process is still writing its final line.
    provider = row["provider"]
    parsed = event_evidence(stream, provider)
    agy_steps = [dict(line=line, usage=step["usage"]) for line, obj in stream
                 if provider == "agy" and (step := obj.get("step_update", {})).get("state") == "DONE" and "usage" in step]
    order = file_text(folder / "order.txt")
    attempt = next((a for a in (task or {}).get("attempts", [])
                    if meta.get("cwd") and (a.get("workspace") or {}).get("path")
                    and Path(a["workspace"]["path"]).resolve() == Path(meta["cwd"]).resolve()), None)
    rate = rates[provider]["models"][row["model"]]
    date = datetime.fromtimestamp(row["started_unix"], SGT).date().isoformat()
    if date >= "2026-12-01":
        rate = rate.get("from_2026_12_01", rate)
    usage = tokens(parsed["usage_events"], provider, rate, rates[provider]["unit"])
    sources = embedded_sources(order, run / "seed", source_paths) if source_paths and row["stage"].startswith("review-") else None
    keep = {event["line"] for key in ("usage_events", "tool_events", "terminal") for event in parsed[key]}
    keep.update(step["line"] for step in agy_steps)
    raw = [dict(launch=row["launch"], line=line, record=obj) for line, obj in stream if line in keep]
    return dict(row, **parsed, usage=usage, agy_usage_steps=agy_steps, rate_date_sgt=date,
                rates_per_million={k: rate[k] for k in ("uncached", "cached", "output")},
                embedded_sources=sources, order=order, hub_attempt=attempt,
                exit=meta.get("exit"), seconds=meta.get("seconds")), raw


def export(lab, output):
    plan = read(lab / "stage2-plan.json")
    if plan is None:
        raise ValueError("expected a Stage 2 lab")
    rates = read(lab / "rates.json")
    status = read(lab / "status.json", {})
    rows = ledger(lab)
    by_provider = {"codex": [], "agy": []}
    raw_events, tools, runs = [], [], []
    for unit in plan["units"]:
        for spec in unit["runs"]:
            name = spec["id"]
            run = lab / name
            info = read(run / "input.json", {})
            task = read(run / "task.json")
            calls = []
            for row in rows:
                if row["run"] != name:
                    continue
                receipt, raw = call_receipt(lab, row, task, rates)
                by_provider[row["provider"]].append(receipt)
                raw_events.extend(raw)
                calls.append(row["launch"])
                tools.extend(dict(launch=row["launch"], run=name, provider=row["provider"], **tool)
                             for tool in receipt["tool_events"])
            start_article = file_text(run / "seed/chapters/01.md")
            final_article = file_text(run / "final.md")
            review_article = None
            if unit["review"]:
                review_article = start_article if spec["pair"] and calls else file_text(run / "draft.md")
            start, final, review_start = map(score_article, (start_article, final_article, review_article))
            runs.append(dict(name=name, unit=unit["id"], status=status.get("runs", {}).get(name, "pending"),
                             input=info, verified_pair_tree=file_text(run / "verified-tree.txt"),
                             hub_state=(task or {}).get("state"), attention=(task or {}).get("attentionReason"),
                             reviews=(task or {}).get("reviews") or [], calls=calls, start=start, final=final,
                             review_start=review_start, start_to_final=changes(start, final),
                             review_start_to_final=changes(review_start, final),
                             start_article=start_article, final_article=final_article, review_start_article=review_article))
    output.mkdir(parents=True, exist_ok=True)
    documents = {
        "plan.json": plan, "rates.json": rates, "status.json": status, "launches.json": rows,
        "registration.json": read(lab / "registration.json"), "engine-build.json": read(lab / "engine-build.json"),
        "runs.json": runs, "usage-codex.json": by_provider["codex"], "usage-agy.json": by_provider["agy"],
        "tools.json": tools,
    }
    for name, value in documents.items():
        pending = output / (name + ".pending")
        jsonfile(pending, value)
        pending.replace(output / name)
    pending = output / "raw-events.jsonl.pending"
    with pending.open("w") as out:
        for row in sorted(raw_events, key=lambda r: (r["launch"], r["line"])):
            out.write(json.dumps(row, ensure_ascii=False) + "\n")
    pending.replace(output / "raw-events.jsonl")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lab")
    parser.add_argument("output", type=Path, nargs="?")
    args = parser.parse_args()
    lab = labdir(args.lab)
    output = (args.output or DEFAULT_OUTPUT).resolve()
    if read(lab / "registration.json", {}).get("simulated") and output == DEFAULT_OUTPUT:
        parser.error("dry-run results must use a separate output directory")
    export(lab, output)
    print(output)


if __name__ == "__main__":
    main()
