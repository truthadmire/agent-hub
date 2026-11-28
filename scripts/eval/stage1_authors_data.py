"""Archive the single-author run receipts and recompute the comparison offline."""
import argparse
import hashlib
import json
import re
import shlex
import subprocess
from collections import Counter
from pathlib import Path
from statistics import mean

from economy_pair_data import scores, session_receipt
from quota_capture import jsonfile, labdir
from quota_events import event_evidence, events
from quota_export import export
from quota_rerun_data import csvfile, grade, read
from quota_run import engine_receipt

HERE = Path(__file__).resolve().parent
PREVIOUS = HERE.parents[1] / "docs/evaluation/economy-pair-data"
SEED_TREE = "51928b20aac6df2629a681b7d3c911ebe33aa1e0"
SOURCE_FILES = ("brief.md", "notes/interview.md", "chapters/01.md")


def collect(lab, dest):
    export(lab, dest, grader=grade)
    jsonfile(dest / "registration.json", read(lab / "stage1-authors"))
    jsonfile(dest / "codex-catalog.json", read(lab / "codex-catalog.json"))
    fresh_catalog = lab / "private/codex/.codex/models_cache.json"
    if fresh_catalog.is_file():
        fresh = read(fresh_catalog)
        model = read(dest / "models.json")["S"]
        selected = [{k: entry[k] for k in ("slug", "default_reasoning_level", "visibility")}
                    for entry in fresh["models"] if entry["slug"] == model]
        assert selected and selected[0]["visibility"] == "list"
        jsonfile(dest / "codex-catalog-run.json", dict(fetched_at=fresh["fetched_at"],
                                                     client_version=fresh["client_version"], models=selected))
    jsonfile(dest / "agy-catalog.json", read(lab / "probes/agy_models.json")["stdout"].splitlines())
    env = read(dest / "environment.json")
    env["engine_build"] = engine_receipt(lab, (lab / "source-head").read_text().strip())
    proof = lab / "source-tree-verified"
    if proof.is_file():
        env["frozen_source_files_matched_to_git"] = int(proof.read_text())
    env["temporary_login_material_remaining"] = any((lab / "private" / relative).exists() for relative in (
        "codex/.codex/auth.json", "agy/.gemini/antigravity-cli/antigravity-oauth-token",
        "agy/Library/Preferences/com.apple.security.plist", "agy/Library/Keychains/login.keychain-db",
    ))
    env["workspace_verification"] = {}
    for action in ("build", "test"):
        log = lab / f"swift-{action}.log"
        if log.is_file():
            env["workspace_verification"][action] = {
                "exit": int((lab / f"swift-{action}.exit").read_text()),
                "sha256": hashlib.sha256(log.read_bytes()).hexdigest(),
                "summary": [line.strip() for line in log.read_text().splitlines()
                            if "Build complete!" in line or "Test Suite 'All tests'" in line
                            or "tests, with " in line][-5:],
            }
    env["verification_head"] = (lab / "verify-head").read_text().strip() if (lab / "verify-head").exists() else None
    env["verification_end_head"] = (lab / "verify-end-head").read_text().strip() if (lab / "verify-end-head").exists() else None
    env["event_lines_verified"] = 0
    streams = {int(p.parent.name.removeprefix("call-")): p.read_bytes().splitlines()
               for p in lab.glob("[SHNK]-*/call-*/stdout.jsonl")}
    with (dest / "raw-events.jsonl").open("rb") as journal:
        for line in journal:
            envelope = json.loads(line)
            raw = streams[envelope["launch"]][envelope["line"] - 1]
            assert line.partition(b',"record":')[2] == raw + b"}\n"
            env["event_lines_verified"] += 1
    jsonfile(dest / "environment.json", env)
    for path in sorted((dest / "runs").glob("*.json")):
        run = read(path)
        source = lab / run["name"]
        task = read(source / "task.json")
        run["brief"] = (source / "seed/brief.md").read_text()
        run["interview"] = (source / "seed/notes/interview.md").read_text()
        run["runtime_config"] = task.get("runtimeConfig")
        run["scope"] = (task.get("plan") or {}).get("items", [])
        run["attempts"] = [
            {k: attempt.get(k) for k in ("id", "provider", "model", "itemID", "state", "failureKind",
                                         "failure", "changedPaths", "integratedCommit")}
            for attempt in task["attempts"]
        ]
        if run["hub_state"] == "completed":
            snapshot = task["workspace"]["snapshot"]
            article = subprocess.check_output(["git", "show", snapshot + ":chapters/01.md"],
                                              cwd=task["workspace"]["path"])
            assert article == (source / "final.md").read_bytes() == run["final_article"].encode()
            run["final_snapshot"] = snapshot
        jsonfile(path, run)
        for n in run["stage_launches"]:
            path_call = dest / "calls" / f"{n:02}.json"
            call = read(path_call)
            folder = source / f"call-{n:02}"
            call["cli_session"] = None
            if call["provider"] == "codex":
                for _, event in events(folder / "stdout.jsonl"):
                    if event.get("type") != "thread.started":
                        continue
                    matches = list((lab / "private/codex/.codex/sessions").rglob(f"*-{event['thread_id']}.jsonl"))
                    if len(matches) == 1:
                        call["cli_session"] = session_receipt(matches[0])
            else:
                call["agy_usage_steps"] = [
                    dict(line=line, step=step.get("step_index"), usage=step["usage"])
                    for line, event in events(folder / "stdout.jsonl")
                    if (step := event.get("step_update", {})).get("state") == "DONE" and "usage" in step
                ]
            if call["exit"] and not call["terminal"]:
                call["stderr_diagnostic"] = (folder / "stderr.txt").read_text(errors="replace").splitlines()[-4:]
            jsonfile(path_call, call)
    originals = {}
    for arm in ("A", "L"):
        for rep in (1, 2, 3):
            name = f"{arm}-long-{rep}"
            run_path = PREVIOUS / "runs" / f"{name}.json"
            run = read(run_path)
            (n,) = run["stage_launches"]
            call_path = PREVIOUS / "calls" / f"{n:02}.json"
            originals[name] = {"run": read(run_path), "call": read(call_path), "source": [
                str(p.relative_to(PREVIOUS.parent)) for p in (run_path, call_path)
            ]}
    jsonfile(dest / "economy-pair-singles.json", originals)


def observed_reads(tools):
    """Count successful tool calls that visibly read each input's content."""
    totals = Counter(dict.fromkeys(SOURCE_FILES, 0))
    for tool in tools:
        params = tool.get("parameters") or {}
        if tool.get("type") in ("read_file", "view_file"):
            if tool.get("status") != "DONE":
                continue
            for f in SOURCE_FILES:
                if any(isinstance(v, str) and (v == f or v.endswith("/" + f)) for v in params.values()):
                    totals[f] += 1
        command = tool.get("command") or params.get("CommandLine") or params.get("Command") or ""
        if tool.get("exit_code", 0) != 0 or tool.get("status") in ("ERROR", "CANCELED", "CANCELLED"):
            continue
        if not command:
            continue
        try:
            argv = shlex.split(command)
            if len(argv) == 3 and argv[1] == "-lc":
                command = argv[2]
        except ValueError:
            pass
        segments = re.split(r"[;\n]|&&|\|\|", command)
        shell_reads = [line for line in segments if
                       re.search(r"^\s*(?:(?:\S+/)?(?:cat|sed|head|tail|rg|grep|awk|nl)\b|git show\b)", line)
                       and "--files" not in line]
        for f in SOURCE_FILES:
            filename = re.escape(f)
            shell = any(re.search(filename + r"(?![\w.])", line) for line in shell_reads)
            python = bool(re.search(rf"(?:Path|open)\(['\"]{filename}['\"]\)\.(?:read\w*)\(", command))
            aliases = re.findall(rf"\b(\w+)\s*=\s*(?:Path\()?['\"]{filename}['\"]", command)
            python = python or any(re.search(rf"\b{alias}\.(?:read_text|read_bytes)\(|\bopen\({alias}[,)\s]", command)
                                   for alias in aliases)
            totals[f] += int(shell or python)
    return dict(totals)


def summarize(run, call, model, provider, name, source, rates):
    snapshot, facts = scores(run.get("final_article"), run)
    delivered = run.get("hub_state") == "completed"
    usage = call.get("usage_events", [])
    raw = usage[-1]["raw"] if usage else {}
    i, c, o = (raw.get(k) for k in (
        "input_tokens", "cached_input_tokens" if provider == "codex" else "cache_read_tokens", "output_tokens"))
    total = i + o if None not in (i, o) else None
    steps = call.get("agy_usage_steps", [])
    agy_split = (provider == "agy" and steps and None not in (i, c, o)
                 and all(sum(s["usage"].get(k, 0) for s in steps) == raw[k]
                         for k in ("input_tokens", "cache_read_tokens", "output_tokens")))
    uncached = (i - c if provider == "codex" else i if agy_split else None) if None not in (i, c) else None
    gross = total + c if agy_split else total if provider == "codex" else None
    if total is not None and "total_tokens" in raw:
        assert raw["total_tokens"] == total
    rate = rates[provider]["models"].get(model)
    def cost(full_input):
        if rate is None or None in (full_input, c, o):
            return None
        return (full_input * rate["uncached"] + c * rate["cached"] + o * rate["output"]) / 1_000_000
    weighted = cost(uncached)
    row = dict(name=name, model=model, provider=provider, source=source, launch=call.get("launch"),
               exit=call.get("exit"), state=run.get("hub_state", "not_started"), attention=run.get("attention"),
               seconds=call.get("seconds"), hub_attempt_state=(call.get("hub") or {}).get("state"),
               input=i, cached=c, output=o, total=total, gross=gross, uncached=uncached, weighted=weighted,
               unit=rates[provider]["unit"],
               snapshot=snapshot if not delivered else None, **((snapshot or {}) if delivered else {}),
               reads=observed_reads(call.get("tool_events", [])), tool_count=len(call.get("tool_events", [])))
    return row, facts if delivered else {}


def derive(dest):
    rates = read(dest / "rates.json")
    calls = {c["launch"]: c for path in (dest / "calls").glob("*.json") for c in [read(path)]}
    ledger = read(dest / "launches.json")
    registration = read(dest / "registration.json")
    assert [r["launch"] for r in ledger] == list(range(1, len(ledger) + 1))
    assert len(ledger) <= registration["limit"] == 16
    assert all(row["started_unix"] >= registration["registered_unix"] for row in ledger)
    assert {r["launch"] for r in ledger if r["stage"] != "probe"} == set(calls)
    raw_by_launch = {n: [] for n in calls}
    for _, envelope in events(dest / "raw-events.jsonl"):
        raw_by_launch[envelope["launch"]].append((envelope["line"], envelope["record"]))
    for n, call in calls.items():
        parsed = event_evidence(raw_by_launch[n], call["provider"])
        for key in ("usage_events", "tool_events", "terminal"):
            assert parsed[key] == call[key], (n, key)
    agy_steps = [s for c in calls.values() for s in c.get("agy_usage_steps", [])]
    if agy_steps:
        assert any(s["usage"]["cache_read_tokens"] > s["usage"]["input_tokens"] for s in agy_steps)

    results, fields, tools = [], [], []
    historical = read(dest / "economy-pair-singles.json")
    frozen = historical["A-long-1"]["run"]
    def record(run, call, model, provider, name, source):
        if run:
            assert run["tree"] == SEED_TREE and run["round_limit"] == 0 and not run["hub_reviews"]
            assert all(run[k] == frozen[k] for k in ("goal", "brief", "interview", "seed_article"))
            baseline = grade(run["seed_article"], run)
            assert (baseline["han"], baseline["targets"], len(baseline["facts"])) == (3768, 34, 60)
            if run.get("final_article") is not None:
                assert grade(run["final_article"], run) == run["final_quality"]
            if call:
                assert call["provider"] == provider and call["stage"] == "draft"
                assert call["argv"][call["argv"].index("--model") + 1] == model == call["hub"]["model"]
                if provider == "agy" and call["reported_model"]:
                    assert call["reported_model"] == model
                session = call.get("cli_session")
                if session and run["hub_state"] == "completed":
                    assert {m["model"] for m in session["models"]} == {model} and not session["reroutes"]
            if source == "stage1":
                cfg = run["runtime_config"]
                assert cfg["enabledRoles"] == ["lead"] and cfg["models"] == {"lead": model}
                lead = "codex" if provider == "codex" else "antigravity"
                assert cfg["roles"]["lead"] == lead
                assert set(cfg["disabledProviders"]) == ({"codex", "antigravity", "dsh"} - {lead})
                assert len(run["attempts"]) <= 1 and len(run["stage_launches"]) <= 1
                if run["hub_state"] == "completed":
                    assert call and call["exit"] == 0 and len(run["attempts"]) == 1
                    assert call["hub"]["changedPaths"] == ["chapters/01.md"]
        row, facts = summarize(run, call, model, provider, name, source, rates)
        results.append(row)
        for key, value in facts.items():
            fields.append(dict(run=name, model=model, field=key,
                               **{k: value.get(k) for k in ("seed", "expected", "values", "seed_error", "status", "printed")}))
        for tool in call.get("tool_events", []):
            tools.append(dict(run=name, model=model, launch=call["launch"], line=tool["line"],
                              tool=tool.get("type"), record=tool))
    for arm, model in read(dest / "models.json").items():
        for rep in (1, 2):
            name = f"{arm}-long-{rep}"
            path = dest / "runs" / f"{name}.json"
            run = read(path) if path.exists() else {}
            ns = run.get("stage_launches", [])
            record(run, calls[ns[0]] if ns else {}, model, "codex" if arm == "S" else "agy", name, "stage1")
    for name, original in historical.items():
        record(original["run"], original["call"], original["call"]["hub"]["model"], "codex", name, "economy-pair")

    means = []
    for model in dict.fromkeys(r["model"] for r in results):
        rows = [r for r in results if r["model"] == model]
        delivered = [r for r in rows if r["state"] == "completed"]
        stats = {}
        for key in ("fixed", "broken_controls", "han", "input", "cached", "output", "total", "gross", "uncached",
                    "weighted", "seconds"):
            values = [r.get(key) for r in delivered]
            stats[key] = mean(values) if values and None not in values else None
        fixed = stats["fixed"]
        efficiency = {k + "_per_10k": fixed * 10000 / stats[k] if fixed is not None and stats[k] else None
                      for k in ("total", "gross", "uncached")}
        misses = Counter(k for r in delivered for k in r["missed_fields"])
        started = [r for r in rows if r["launch"] is not None]
        spent = {}
        for key in ("input", "cached", "output", "total", "gross", "uncached", "weighted", "seconds"):
            values = [r[key] for r in started]
            spent[key] = mean(values) if values and None not in values else None
        means.append(dict(model=model, provider=rows[0]["provider"], source=rows[0]["source"], n=len(delivered),
                          planned=len(rows), started=len(started), **stats, **efficiency,
                          effective_fixes_per_start=sum(r["fixed"] for r in delivered) / len(started) if started else None,
                          mean_usage_per_start=spent, missed_counts=dict(misses)))
    jsonfile(dest / "per-run.json", results)
    jsonfile(dest / "by-model.json", means)
    csvfile(dest / "facts.csv", fields)
    jsonfile(dest / "tools.json", tools)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dest", type=Path)
    parser.add_argument("--lab")
    args = parser.parse_args()
    if args.lab:
        collect(labdir(args.lab), args.dest)
    derive(args.dest)
