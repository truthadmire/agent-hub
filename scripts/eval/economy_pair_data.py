"""Archive isolated Codex/HUB receipts and recompute the economy-pair experiment offline."""
import argparse
import hashlib
import json
import re
import shutil
from collections import defaultdict
from pathlib import Path
from statistics import mean

from quota_capture import jsonfile, labdir
from quota_events import event_evidence, events
from quota_rerun_data import STAGES, collect, csvfile, grade, read


HERE = Path(__file__).resolve().parent
FROZEN = HERE.parents[1] / "docs/evaluation/review-loop-quota-rerun-data/runs/A-long-1.json"
RATE_CARD = HERE.parents[1] / "docs/evaluation/economy-pair-data/credit-rates.json"
TOKEN_FIELDS = ("input", "cached", "output", "total", "uncached")


def session_receipt(session):
    """Keep model, token and quota evidence from the isolated CLI without conversation content."""
    models, windows, reroutes, responses = [], [], [], []
    for line, record in events(session):
        payload = record.get("payload", {})
        event = payload.get("type")
        if record["type"] == "turn_context" or event == "thread_settings_applied":
            context = payload.get("thread_settings", payload)
            models.append(dict(line=line, event=event or record["type"], model=context.get("model")))
        if event == "model_reroute":
            reroutes.append({k: payload.get(k) for k in ("from_model", "to_model", "reason")})
        if record["type"] == "token_usage_record":
            responses.append(dict(line=line, response_id_sha256=hashlib.sha256(payload["response_id"].encode()).hexdigest(),
                                  usage=payload["usage"]))
        limits = payload.get("rate_limits")
        if limits:
            windows.append(dict(line=line, limit_id=limits.get("limit_id"),
                                individual_limit_reported=limits.get("individual_limit") is not None,
                                windows={k: {s: limits[k].get(s) for s in ("used_percent", "window_minutes")}
                                         for k in ("primary", "secondary") if limits.get(k)}))
    return dict(models=models, reroutes=reroutes, responses=responses, first_window=windows[0] if windows else None,
                last_window=windows[-1] if windows else None)


def export(lab, dest):
    if not (lab / "economy-pair").is_file():
        raise ValueError("expected an economy-pair lab")
    collect(lab, dest)
    env = read(dest / "environment.json")
    env["checkout_at_export"] = env["commit"]
    engine = lab / "engine-build.json"
    if engine.is_file():
        env["engine_build"] = read(engine)
        env["commit"] = env["engine_build"]["commit"]
        assert env["engine_build"]["binary_sha256"] == hashlib.sha256((lab / "QuotaEngine").read_bytes()).hexdigest()
    for point in ("start", "end"):
        revision = lab / f"verify-{point}-head.txt"
        if revision.is_file():
            env[f"workspace_verification_{point}_head"] = revision.read_text().strip()
    frozen = {}
    for action in ("build", "test"):
        log = lab / f"frozen-swift-{action}.log"
        status = lab / f"frozen-swift-{action}.exit"
        if log.is_file() and status.is_file():
            output = log.read_text()
            frozen[action] = dict(exit=int(status.read_text()), sha256=hashlib.sha256(log.read_bytes()).hexdigest(),
                                  summaries=re.findall(r"Test Suite 'All tests' (?:passed|failed) at [^\n]*\n\s*([^\n]+)", output),
                                  build_complete=[s for s in output.splitlines() if "Build complete!" in s])
    env["frozen_verification"] = frozen
    env["temporary_oauth_copy_present_at_export"] = (lab / "private/codex/.codex/auth.json").is_file()
    jsonfile(dest / "environment.json", env)
    if (dest / RATE_CARD.name).resolve() != RATE_CARD.resolve():
        shutil.copyfile(RATE_CARD, dest / RATE_CARD.name)
    if (lab / "lock-test.json").is_file():
        shutil.copyfile(lab / "lock-test.json", dest / "lock-test.json")
    jsonfile(dest / "registration.json", read(lab / "economy-pair"))
    profile = lab / "private/codex/.codex"
    sessions = profile / "sessions"
    if (profile / "models_cache.json").is_file():
        catalog = read(profile / "models_cache.json")
        selected = set(read(dest / "models.json").values())
        entries = [{k: m.get(k) for k in ("slug", "default_reasoning_level", "service_tiers")} | {"field_names": sorted(m)}
                   for m in catalog["models"] if m["slug"] in selected]
        jsonfile(dest / "cli-catalog.json", dict(fetched_at=catalog["fetched_at"], client_version=catalog["client_version"],
                                                models=entries))
    for path in sorted((dest / "calls").glob("*.json")):
        call = read(path)
        stdout = lab / call["run"] / f"call-{call['launch']:02}/stdout.jsonl"
        ids, started, finished = [], set(), set()
        for line, event in events(stdout):
            level = event.get("type")
            if level == "thread.started":
                ids.append(event["thread_id"])
            item = event.get("item", {})
            if not item or item.get("type") in ("agent_message", "reasoning"):
                continue
            if level == "item.started":
                started.add(item["id"])
            if level == "item.completed":
                finished.add((item["id"], line))
        if finished != {(t["id"], t["line"]) for t in call["tool_events"]}:
            raise ValueError(f"unarchived CLI tool event in {path.name}")
        call["unfinished_tool_ids"] = sorted(started - {key for key, _ in finished})
        if len(ids) > 1:
            raise ValueError("expected one fresh thread per CLI")
        call["cli_session"] = None
        if ids:
            files = list(sessions.rglob(f"*-{ids[0]}.jsonl"))
            if len(files) == 1:
                call["cli_session"] = dict(thread_id=ids[0], **session_receipt(files[0]))
        jsonfile(path, call)


def count_tokens(call):
    receipts = call["usage_events"]
    if len(receipts) > 1:
        raise ValueError("expected at most one terminal usage per Codex process")
    if not receipts:
        return dict.fromkeys(TOKEN_FIELDS)
    usage = receipts[0]["raw"]
    i, c, o = (usage[k] for k in ("input_tokens", "cached_input_tokens", "output_tokens"))
    if not 0 <= c <= i or o < 0:
        raise ValueError("invalid terminal usage")
    return dict(input=i, cached=c, output=o, total=i+o, uncached=i-c)


def aggregate(rows):
    return {k: sum(r[k] for r in rows) if all(r[k] is not None for r in rows) else None for k in TOKEN_FIELDS}


def scores(article, run):
    if article is None:
        return None, {}
    q = grade(article, run)
    facts = q["facts"]
    controls = sorted(k for k, f in facts.items() if not f["seed_error"] and f["status"] != "correct")
    return dict(fixed=q["fixed"], missed=q["targets"]-q["fixed"], new_wrong=q["new_wrong"], missing=q["missing"],
                broken_controls=len(controls), bad_controls=controls, han=q["han"], sections=q["sections"],
                missed_fields=sorted(k for k, f in facts.items() if f["seed_error"] and f["status"] != "correct"),
                new_wrong_fields=sorted(k for k, f in facts.items() if f["status"] == "new_wrong"),
                missing_fields=sorted(k for k, f in facts.items() if f["status"] == "missing")), facts


def check_evidence(call, run):
    ev = call["review_evidence"]
    patch = call["snapshot_diff"]["text"]
    article = run["draft_article"] if call["stage"] == "review-1" else run["final_article"]
    if ev["kind"] == "full_text":
        body = article
        assert "=== chapters/01.md ===\n" + body + "\n" in call["prompt"]
    else:
        match = re.search(r"```diff\n(.*?)\n```", call["prompt"], re.S)
        body = match[1] if match else ""
        assert body == patch
    assert len(body.encode()) == ev["body_bytes"] and hashlib.sha256(body.encode()).hexdigest() == ev["body_sha256"]
    assert len(article.encode()) == ev["snapshot_text_bytes"] and len(patch.encode()) == ev["snapshot_diff_bytes"]
    assert len(call["prompt"].encode()) == ev["prompt_bytes"]
    assert (run["brief"] in call["prompt"]) == ev["full_brief_in_prompt"]
    assert (run["interview"] in call["prompt"]) == ev["full_interview_in_prompt"]


def derive(dest):
    frozen = read(FROZEN)
    catalog = read(dest / "models.json")
    rates = read(dest / "credit-rates.json")["models"]
    starts = read(dest / "launches.json")
    registration = read(dest / "registration.json")
    assert len(starts) <= registration["limit"] == 30 and registration["registered_unix"] <= starts[0]["started_unix"]
    assert [s["launch"] for s in starts] == list(range(1, 1+len(starts))) and all(s["provider"] == "codex" for s in starts)
    if (dest / "lock-test.json").is_file():
        lock = read(dest / "lock-test.json")
        accepted = [r["reservation"] for r in lock["results"] if r["reservation"] is not None]
        assert sorted(accepted) == list(range(1, registration["limit"]+1)) and len(accepted) == lock["accepted"]
        assert len(lock["results"])-len(accepted) == lock["rejected"] and lock["real_cli_starts"] == 0
    calls = {c["launch"]: c for p in (dest / "calls").glob("*.json") for c in [read(p)]}
    assert set(calls) == {s["launch"] for s in starts if s["stage"] != "probe"}
    raw = defaultdict(list)
    for row in (dest / "raw-events.jsonl").read_text().splitlines():
        r = json.loads(row)
        raw[r["launch"]].append((r["line"], r["record"]))
    assert set(raw) <= set(calls)
    stages, tool_rows, runs, fields, models = [], [], [], [], []
    seen_launches = []
    for path in sorted((dest / "runs").glob("*.json")):
        run = read(path)
        arm, name = run["arm"], run["name"]
        assert all(run[key] == frozen[key] for key in ("goal", "tree", "seed_article", "brief", "interview"))
        q = grade(run["seed_article"], run)
        assert q == run["seed_quality"] and (q["han"], q["targets"], len(q["facts"])) == (3768, 34, 60)
        config = run["runtime_config"]
        assert run["project"] == dict(workMode="text", crossReview=True, reviewRounds=2 if arm == "E" else 0)
        assert set(config["enabledRoles"]) == ({"lead", "review"} if arm == "E" else {"lead"})
        assert all(config["roles"][role] == "codex" for role in config["enabledRoles"])
        assert set(config["disabledProviders"]) == {"antigravity","dsh"} and not config["allowedFallbacks"] and not config["paidProviders"]
        lead = catalog["astra"] if arm == "A" else catalog["luna"]
        assert config["models"]["lead"] == lead and config["models"]["review"] == catalog["astra"]
        by_id = {a["id"]: a for a in run["attempts"]}
        for a in by_id.values():
            assert a["provider"] == "codex" and a["model"] == config["models"][a["role"]]
        for review in run["hub_reviews"]:
            assert arm == "E" and review["reviewerProvider"] == "codex" and review["authorProviders"] == ["codex"]
            assert review["reviewerModel"] == catalog["astra"] and review["authorModels"] == [catalog["luna"]]
            assert review["selfReview"] is False and by_id[review["attemptID"]]["model"] == review["reviewerModel"]
        observations = []
        for n in run["stage_launches"]:
            c = calls[n]
            assert c["run"] == name and c["provider"] == "codex" and starts[n-1]["stage"] == c["stage"]
            assert starts[n-1]["run"] == name
            source = event_evidence(raw[n], "codex")
            assert all(source[k] == c[k] for k in ("usage_events", "tool_events", "terminal"))
            model = by_id[c["hub"]["id"]]["model"]
            assert c["argv"][c["argv"].index("--model")+1] == c["hub"]["model"] == model
            session = c.get("cli_session")
            if session:
                assert not session["reroutes"] and all(x["model"] == model for x in session["models"])
                responses = session["responses"]
                assert len({x["response_id_sha256"] for x in responses}) == len(responses)
                if responses and c["usage_events"]:
                    terminal = c["usage_events"][0]["raw"]
                    for k in ("input_tokens", "cached_input_tokens", "output_tokens"):
                        assert sum(x["usage"][k] for x in responses) == terminal[k]
            obs = dict(run=name, stage=c["stage"], launch=n, model=model, **count_tokens(c), calls=1,
                       seconds=c["seconds"], exit=c["exit"], hub=c["hub"]["state"], failure=c["hub"]["failureKind"],
                       task_state=run["hub_state"], attention=run["attention"], tool_calls=len(c["tool_events"]),
                       usage_responses=len(session["responses"]) if session else None)
            ev = c.get("review_evidence", {})
            if ev:
                check_evidence(c, run)
            obs.update(evidence=ev.get("kind"), evidence_bytes=ev.get("body_bytes"), order_bytes=len(c["prompt"].encode()))
            observations.append(obs)
            originals = dict(raw[n])
            for tool in c["tool_events"]:
                item = originals[tool["line"]]["item"]
                output = item.get("aggregated_output", "")
                unnumbered = re.sub(r"(?m)^\s*\d+\t", "", output)
                full = [label for label, versions in (("brief.md",[run["brief"]]), ("notes/interview.md",[run["interview"]]),
                        ("chapters/01.md",[run[s+"_article"] for s in ("seed","draft","final")]))
                        if any(v and (v.strip() in output or v.strip() in unnumbered) for v in versions)]
                tool_rows.append(dict(run=name, stage=c["stage"], launch=n, line=tool["line"], tool=tool["type"],
                                      status=tool.get("status"), exit=tool.get("exit_code"), full_text_returned=",".join(full),
                                      arguments=tool.get("command") or json.dumps(tool.get("changes",tool.get("arguments")),ensure_ascii=False),
                                      excerpt=tool.get("output_excerpt")))
        seen_launches.extend(run["stage_launches"])
        checks = [v for v in run["verifications"] if v["command"] and v["required"] and v["snapshot"] == run["final_snapshot"]]
        delivered = run["hub_state"] == "completed"
        if delivered:
            assert checks and all(v["state"] == "passed" and v["exitCode"] == 0 for v in checks)
        for stage in STAGES:
            active = [r for r in observations if r["stage"] == stage]
            if active:
                stages.extend(active)
                continue
            local = checks if stage == "verification" else []
            stages.append(dict(run=name, stage=stage, launch=None, model=None, **dict.fromkeys(TOKEN_FIELDS), calls=0,
                               seconds=sum(v["endedAt"]-v["startedAt"] for v in local) if local else None,
                               exit=",".join(str(v["exitCode"]) for v in local) if local else None,
                               hub=",".join(v["state"] for v in local) if local else "local_plan" if stage=="plan" and
                                   any(e["kind"]=="plan.created" for e in run["hub_events"]) else "not_started",
                               failure=None, task_state=run["hub_state"], attention=run["attention"], tool_calls=0, usage_responses=0,
                               evidence=None, evidence_bytes=None, order_bytes=None))
        for model in sorted({r["model"] for r in observations}):
            selected = [r for r in observations if r["model"] == model]
            m = aggregate(selected)
            credits = (sum(m[k]*v for k,v in rates[model].items())/1e6 if m["total"] is not None else None)
            models.append(dict(run=name, arm=arm, model=model, calls=len(selected), **m, standard_credit_scenario=credits))
        draft, before = scores(run["draft_article"], run)
        final, after = scores(run["final_article"] if draft else None, run)
        if final:
            assert grade(run["final_article"], run) == run["final_quality"]
        recovered = sorted(k for k in before if before[k]["seed_error"] and before[k]["status"] != "correct" and after[k]["status"] == "correct")
        lost = sorted(k for k in before if before[k]["seed_error"] and before[k]["status"] == "correct" and after[k]["status"] != "correct")
        for k, f in q["facts"].items():
            fields.append(dict(run=name, field=k, seed_error=f["seed_error"], expected=f["expected"], seed=f["seed"],
                               draft=before.get(k,{}).get("status"), final=after.get(k,{}).get("status"),
                               draft_values=json.dumps(before.get(k,{}).get("values"),ensure_ascii=False),
                               final_values=json.dumps(after.get(k,{}).get("values"),ensure_ascii=False)))
        runs.append(dict(run=name, arm=arm, delivered=delivered, state=run["hub_state"], attention=run["attention"],
                         route=[r["stage"] for r in observations], calls=len(observations), **aggregate(observations),
                         seconds=sum(r["seconds"] for r in observations), draft=draft, final=final,
                         recovered=recovered, lost=lost, reviews=[r["verdict"] for r in run["hub_reviews"]]))
    assert sorted(seen_launches) == sorted(calls)
    csvfile(dest/"stages.csv", stages)
    csvfile(dest/"tools.csv", tool_rows)
    csvfile(dest/"quality.csv", fields)
    csvfile(dest/"by-model.csv", models)
    jsonfile(dest/"per-run.json", runs)
    summary = {}
    for arm in ("A", "E", "L"):
        subset = [r for r in runs if r["arm"] == arm]
        if not subset:
            continue
        group_models = {}
        for model in catalog.values():
            m = [r for r in models if r["arm"] == arm and r["model"] == model]
            group_models[model] = aggregate(m)
        values = [r["standard_credit_scenario"] for r in models if r["arm"] == arm]
        quality = {}
        for version in ("draft", "final"):
            graded = [r[version] for r in subset if r[version] is not None]
            quality[version] = dict(scored=len(graded), **{k: sum(g[k] for g in graded) for k in
                                    ("fixed", "missed", "new_wrong", "missing", "broken_controls")})
        quality.update(recovered=sum(len(r["recovered"]) for r in subset), lost=sum(len(r["lost"]) for r in subset))
        summary[arm] = dict(n=len(subset), deliveries=sum(r["delivered"] for r in subset), sum=aggregate(subset),
                            mean={k: mean(r[k] for r in subset) if all(r[k] is not None for r in subset) else None
                                  for k in TOKEN_FIELDS}, by_model_sum=group_models, quality=quality,
                            standard_credits_mean=sum(values)/len(subset) if all(v is not None for v in values) else None)
    comparisons = {}
    if "A" in summary and "E" in summary:
        a, e = summary["A"], summary["E"]
        for k in ("total","uncached"):
            strong = e["by_model_sum"][catalog["astra"]][k]
            cheap = e["by_model_sum"][catalog["luna"]][k]
            if None in (a["mean"][k], e["mean"][k], strong, cheap) or not a["mean"][k] or not cheap:
                continue
            delta = e["mean"][k] - a["mean"][k]
            comparisons[k] = dict(E_minus_A_per_run=delta, percent=100*delta/a["mean"][k],
                                  break_even_weight=(a["mean"][k]*e["n"]-strong)/cheap)
        comparisons["all_delivered"] = all(g["n"] == g["deliveries"] for g in (a,e))
    response_counts = [r["usage_responses"] for r in stages if r["calls"]]
    budget = dict(limit=registration["limit"], starts=len(starts), probes=len(starts)-len(calls),
                  task_starts=len(calls), remaining=registration["limit"]-len(starts))
    jsonfile(dest/"summary.json", dict(arms=summary, observed_E_vs_A=comparisons, budget=budget, all_tasks=aggregate(runs),
                                       tool_events=len(tool_rows), usage_responses=sum(response_counts) if None not in response_counts else None))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    live = sub.add_parser("export")
    live.add_argument("lab", type=labdir)
    live.add_argument("data", type=Path)
    sub.add_parser("recompute").add_argument("data", type=Path)
    args = parser.parse_args()
    if args.action == "export":
        export(args.lab, args.data)
    derive(args.data)
