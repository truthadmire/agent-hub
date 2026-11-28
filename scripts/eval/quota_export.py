"""Export a small allowlisted evidence bundle. Never export OAuth, CLI logs or thoughts."""
import argparse
import csv
import hashlib
import json
import re
import statistics
import subprocess
from collections import defaultdict
from pathlib import Path
from quota_capture import jsonfile, labdir
from quota_events import evidence, final_text
from quota_quality import quality


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def export(lab, dest, grader=None):
    dest.mkdir(parents=True,exist_ok=True)
    for sub in ("runs","calls"):
        (dest/sub).mkdir(exist_ok=True)
    starts = [json.loads(s) for s in (lab/"launches.jsonl").read_text().splitlines()]
    for item in starts:
        if item["stage"]!="probe":
            continue
        data=json.loads((lab/"probes"/("launch-%02d.json"%item["launch"])).read_text())
        item.update(exit=data["exit"],seconds=data["seconds"])
        args=item["argv"]
        streams=(data["stdout"]+"\n"+data["stderr"]).strip()
        if args==["--version"]:
            item["version" if item["exit"] == 0 else "diagnostic"]=streams.splitlines()[0] if streams else None
        if args==["login","status"]:
            item["chatgpt_login_verified"]="chatgpt" in streams.lower()
        if args==["models"]:
            item["catalog"]=[s.split("\t")[0] for s in data["stdout"].splitlines() if "\t" in s]
            if item["exit"]:
                item["diagnostic"]="Please sign in" if "please sign in" in streams.lower() else "catalog unavailable"
    jsonfile(dest/"launches.json",starts)
    settings=json.loads((lab/"settings.json").read_text())
    economy = (lab/"economy-pair").is_file()
    stage1 = (lab/"stage1-authors").is_file()
    model_keys = ("astra", "luna") if economy else ("codex_model", "agy_model")
    models = settings["stage1_models"] if stage1 else {k:settings[k] for k in model_keys}
    jsonfile(dest/"models.json",models)
    root=Path(__file__).resolve().parents[2]
    def version(*argv):
        return subprocess.check_output(argv,cwd=root,text=True).strip()
    env=dict(commit=version("git","rev-parse","HEAD"),branch=version("git","branch","--show-current"),
             macOS=version("sw_vers","-productVersion"),swift=version("swift","--version"))
    testlog=lab/"swift-test.log"
    if testlog.exists():
        rows=re.findall(r"Test Suite 'All tests' (passed|failed) at [^\n]*\n\s*([^\n]+)",testlog.read_text())
        env.update(test_summaries=rows,test_log_sha256=digest(testlog))
    jsonfile(dest/"environment.json",env)
    journal = []
    pattern = "[SHNK]-*" if stage1 else ("[AEL]-*" if economy else "[ABC]-*")
    for run in sorted(p for p in lab.glob(pattern) if p.is_dir()):
        if not (run/"task.json").exists():
            raise RuntimeError("task not yet terminal: "+run.name)
        task=json.loads((run/"task.json").read_text())
        spec=json.loads((run/"input.json").read_text())
        size=spec["size"]
        def grade(text):
            return grader(text, spec) if grader else quality(text, size)
        attempts={Path(a['workspace']['path']).name:a for a in task["attempts"] if a.get("workspace")}
        finals=(run/"final.md").read_text() if (run/"final.md").exists() else None
        calls=[]
        for folder in sorted(run.glob("call-*")):
            meta=json.loads((folder/"meta.json").read_text())
            payload=evidence(folder/"stdout.jsonl",meta["provider"])
            lines = (folder / "stdout.jsonl").read_bytes().splitlines()
            keep = {event["line"] for key in ("usage_events", "tool_events", "terminal") for event in payload[key]}
            for line in sorted(keep):
                journal.append((meta["launch"], line, lines[line-1]))
            attempt=attempts[Path(meta["cwd"]).name]
            call={**meta,**payload,"stdout_sha256":digest(folder/"stdout.jsonl"),
                  "stderr_sha256":digest(folder/"stderr.txt"),"prompt":(folder/"order.txt").read_text(),
                  "hub":{k:attempt.get(k) for k in ("id","itemID","role","model","state","failureKind","inputTokens","outputTokens","changedPaths","integratedCommit")}}
            if (folder/"engine-order.txt").exists():
                call["before_manual_forwarding"]=(folder/"engine-order.txt").read_text()
            if meta["stage"].startswith("review-"):
                call["cli_final_response"]=final_text(folder/"stdout.jsonl",meta["provider"])
            jsonfile(dest/"calls"/("%02d.json"%meta["launch"]),call)
            calls.append(meta["launch"])
        baseline=(run/"seed/chapters/01.md").read_text()
        verifications=[{"name":v["name"],"actor":v.get("actor"),"state":v["state"]} for v in task["verifications"]]
        reviews=[{k:r.get(k) for k in ("round","attemptID","verdict","summary","outcome","resolved","issues")} for r in task.get("reviews",[])]
        record=dict(name=run.name,**spec,goal=(run/"goal.txt").read_text(),round_limit=task.get("reviewRounds"),
                    stage_launches=calls,hub_state=task["state"],attention=task.get("attentionReason"),
                    seed_article=baseline,seed_quality=grade(baseline),final_article=finals,
                    final_quality=grade(finals) if finals is not None else None,hub_reviews=reviews,verifications=verifications)
        jsonfile(dest/"runs"/(run.name+".json"),record)
    # Put the original JSON bytes inside a provenance envelope. Only terminal tool
    # and result/usage events are published. Other stream categories stay in TMPDIR.
    with (dest / "raw-events.jsonl").open("wb") as output:
        for launch, line, raw in sorted(journal):
            prefix = f'{{"launch":{launch},"line":{line},"record":'.encode()
            output.write(prefix + raw + b"}\n")


def totals(values):
    return None if not values or any(v is None for v in values) else sum(values)


def rows(dest):
    calls={d["launch"]:d for p in (dest/"calls").glob("*.json") for d in [json.loads(p.read_text())]}
    source = {}
    with (dest / "raw-events.jsonl").open() as journal:
        for raw in journal:
            event = json.loads(raw)
            source[event["launch"], event["line"]] = event["record"]
    for launch, call in calls.items():
        for event in call["usage_events"]:
            record = source[launch, event["line"]]
            usage = record["usage"] if call["provider"] == "codex" else record["result"]["usage"]
            if usage != event["raw"]:
                raise ValueError(f"usage does not match raw stdout for launch {launch}")
    table=[]
    for p in sorted((dest/"runs").glob("*.json")):
        run=json.loads(p.read_text())
        for stage in ("plan","draft","review-1","revise-1","review-2"):
            selected=[calls[n] for n in run["stage_launches"] if calls[n]["stage"]==stage]
            counts={"input":[],"cache":[],"output":[]}
            for c in selected:
                # One work order per fresh CLI session. agy reports its cumulative result
                # once; Codex reports the turn's total. Never add a cache field to input.
                usage=c["usage_events"][-1]["raw"] if c["usage_events"] else {}
                for key,field in (("input","input_tokens"),("output","output_tokens"),("cache","cached_input_tokens" if c["provider"]=="codex" else "cache_read_tokens")):
                    counts[key].append(usage.get(field))
            table.append(dict(run=run["name"],stage=stage,calls=len(selected),**{k:totals(v) for k,v in counts.items()},
                              seconds=totals([c.get("seconds") for c in selected]),launches=",".join(str(c["launch"]) for c in selected),
                              exits=",".join(str(c.get("exit")) for c in selected),
                              hub=",".join(c["hub"]["failureKind"] or c["hub"]["state"] for c in selected)))
    return table


def derive(dest):
    table=rows(dest)
    with (dest/"stages.csv").open("w",newline="") as out:
        w=csv.DictWriter(out,fieldnames=table[0]);w.writeheader();w.writerows(table)
    summary=[]
    for p in sorted((dest/"runs").glob("*.json")):
        run=json.loads(p.read_text())
        used=[r for r in table if r["run"]==run["name"] and r["calls"]]
        fields={k:totals([r[k] for r in used]) for k in ("input","cache","output","seconds","calls")}
        q=quality(run["final_article"],run["size"]) if run["final_article"] is not None else None
        if q!=run["final_quality"] or quality(run["seed_article"],run["size"])!=run["seed_quality"]:
            raise ValueError("quality evidence and scorer disagree for "+run["name"])
        summary.append(dict(run=run["name"],**fields,total=totals([fields["input"],fields["output"]]),state=run["hub_state"],attention=run["attention"],
                            fixed=q["fixed"] if q else None,targets=q["targets"] if q else None,new_wrong=q["new_wrong"] if q else None,
                            missing=q["missing"] if q else None,han=q["han"] if q else None))
    jsonfile(dest/"totals.json",summary)
    # Replicates are independent tasks, never individual starts/retries within a task.
    samples = defaultdict(list)
    for row in [*table, *summary]:
        if not row["calls"]:
            continue
        name = row["run"]
        arm, size, _, *suffix = name.split("-")
        stage = row.get("stage", "total")
        design = "-".join(suffix) if suffix else "natural"
        values = dict(row, total=totals([row["input"], row["output"]]))
        samples[design, arm, size, stage].append(values)
    estimates = []
    for (design, arm, size, stage), values in sorted(samples.items()):
        estimate = dict(design=design, arm=arm, size=size, stage=stage, n=len(values))
        for field in ("input", "cache", "output", "total", "seconds", "calls"):
            observed = [row[field] for row in values if row[field] is not None]
            for label, operation in [("mean", statistics.mean), ("min", min), ("max", max)]:
                estimate[f"{field}_{label}"] = operation(observed) if len(observed) == len(values) else None
        estimates.append(estimate)
    with (dest / "replicate-summary.csv").open("w", newline="") as output:
        writer = csv.DictWriter(output, fieldnames=estimates[0])
        writer.writeheader()
        writer.writerows(estimates)
    comparisons=[]
    for size in ("short","long"):
        for label,numerator,denominator in [
            ("B-C","B-"+size+"-1","C-"+size+"-1"),
            ("B-A","B-"+size+"-1","A-"+size+"-1"),
            ("fixed B-C","B-"+size+"-1-fixed","C-"+size+"-1-fixed"+("-edit" if size=="short" else ""))]:
            sums={r["run"]:r for r in summary}
            if numerator not in sums or denominator not in sums:
                continue
            for stage in ("total","plan","draft","review-1","revise-1","review-2"):
                if stage=="total":
                    if label.startswith("fixed") and size=="short":
                        continue  # No C re-review: a two-stage sum cannot be compared.
                    left,right=sums[numerator],sums[denominator]
                else:
                    lookup={r["run"]:r for r in table if r["stage"]==stage and r["calls"]}
                    if numerator not in lookup or denominator not in lookup:
                        continue
                    left,right=lookup[numerator].copy(),lookup[denominator].copy()
                    for side in (left,right):
                        side["total"]=totals([side["input"],side["output"]])
                c=dict(size=size,comparison=label,stage=stage,numerator=numerator,denominator=denominator)
                for field in ("input","cache","output","total","calls","seconds"):
                    x,y=left[field],right[field]
                    c[field+"_delta"]=x-y if x is not None and y is not None else None
                    c[field+"_pct"]=100*(x-y)/y if x is not None and y else None
                comparisons.append(c)
    if comparisons:
        with (dest/"comparisons.csv").open("w",newline="") as out:
            w=csv.DictWriter(out,fieldnames=comparisons[0]);w.writeheader();w.writerows(comparisons)
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["export", "recompute"])
    parser.add_argument("paths", nargs="+")
    args = parser.parse_args()
    expected = 2 if args.action == "export" else 1
    if len(args.paths) != expected:
        parser.error("use export LAB DESTINATION or recompute DESTINATION")
    dest = Path(args.paths[-1])
    if args.action == "export":
        export(labdir(args.paths[0]), dest)
    for row in derive(dest):
        print(row["run"], row["calls"], row["input"], row["cache"], row["output"], row["total"],
              row["state"], row["attention"])
