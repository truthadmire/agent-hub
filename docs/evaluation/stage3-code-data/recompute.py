"""Offline audit. Only temporary Git object storage and scored tree copies are used."""
import argparse
import ast
from collections import Counter
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
EVAL = HERE.parent
SCRIPTS = EVAL.parents[1] / "scripts/eval"
SEED = SCRIPTS / "code-seed"
SCORER = SCRIPTS / "code-scorer/score.py"
LEDGER = "tests/test_ledger.py"
FAMILIES = ("codex", "agy")
BATCHES = {"A": "stage3-data", "B": "stage3b-data"}


def read(path):
    return json.loads(path.read_text())


def run(args, **options):
    return subprocess.check_output(args, **options)


def extract(repo, tree, dest):
    # The pack contains only registered trees and blobs, including the historical
    # cache blobs. Omit caches in the working copy just as the scorer does.
    dest.mkdir()
    listing = run(["git", "-C", repo, "ls-tree", "-r", tree], text=True)
    for line in listing.splitlines():
        obj, name = line.split("\t")
        mode, kind, oid = obj.split()
        assert mode == "100644" and kind == "blob" and not Path(name).is_absolute() and ".." not in Path(name).parts
        if "__pycache__" in Path(name).parts:
            continue
        target = dest / name
        target.parent.mkdir(exist_ok=True, parents=True)
        target.write_bytes(run(["git", "-C", repo, "cat-file", "blob", oid]))


def total_usage(calls):
    return {family: {k: round(sum(c[k] for c in calls if c["provider"] == family), 10)
                     for k in ("raw", "including_cache", "weighted")}
            for family in FAMILIES}


def cost(call, events, rates):
    provider = call["provider"]
    e = call["usage_events"][-1]
    rec = events[call["launch"], e["line"]]
    if provider == "codex":
        assert rec["type"] == "turn.completed"
        u = rec["usage"]
        cached = u["cached_input_tokens"]
        uncached = u["input_tokens"] - cached
    else:
        assert rec["event"] == "result"
        u = rec["result"]["usage"]
        cached = u["cache_read_tokens"]
        uncached = u["input_tokens"]
    assert u == e["raw"]
    raw = u["input_tokens"] + u["output_tokens"]
    inc = raw + (cached if provider == "agy" else 0)
    rate = rates[provider]["models"][call["model"]]
    assert all(rate[k] == call["rates_per_million"][k] for k in ("cached", "uncached", "output"))
    weighted = (cached*rate["cached"] + uncached*rate["uncached"] + u["output_tokens"]*rate["output"])/1e6
    assert math.isclose(weighted, call["usage"]["weighted"]) and raw == call["usage"]["raw_total"]
    return dict(launch=call["launch"], provider=provider, model=call["model"], phase=call["phase"],
                raw=raw, including_cache=inc, weighted=weighted, stdout_line=e["line"])


def audit_tests(root):
    def defs(body):
        d = {n.name: n for n in body if isinstance(n, (ast.FunctionDef, ast.ClassDef))}
        assert len(d) == sum(isinstance(n, (ast.FunctionDef, ast.ClassDef)) for n in body)
        return d

    original = ast.parse((SEED/LEDGER).read_bytes())
    candidate = ast.parse((root/LEDGER).read_bytes())
    classes = defs(candidate.body)
    kept = 0
    for node in original.body:
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            for alias in node.names:
                assert any(type(n) == type(node) and getattr(n, "module", None) == getattr(node, "module", None)
                           and ast.dump(alias) in [ast.dump(a) for a in n.names] for n in candidate.body)
        elif isinstance(node, ast.ClassDef):
            new = classes[node.name]
            old_names = defs(node.body)
            assert all(ast.dump(defs(new.body)[k]) == ast.dump(v) for k, v in old_names.items())
            kept += sum(k.startswith("test") for k in old_names)
            assert all(isinstance(n, ast.FunctionDef) and n.name.startswith("test") for n in new.body)
            assert not new.decorator_list and ast.dump(new.bases[0]) == ast.dump(node.bases[0])
        else:
            assert ast.dump(node) in [ast.dump(n) for n in candidate.body]
    run_tests = subprocess.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", "tests"],
                               cwd=root, capture_output=True, text=True)
    visible = int(re.search(r"Ran (\d+) tests?", run_tests.stderr)[1])
    # Also run the untouched seed test module against the final implementation.
    original_run = subprocess.run(
        [sys.executable, "-B", "-m", "unittest", "discover", "-s", str(SEED/"tests"), "-p", "test_ledger.py"],
        cwd=root, capture_output=True, text=True)
    assert "Ran 25 tests" in original_run.stderr and "skipped=" not in original_run.stderr
    return dict(original_methods_unchanged=kept, visible=visible, exit=run_tests.returncode,
                unedited_seed_tests_exit=original_run.returncode,
                original_file_changed=(SEED/LEDGER).read_bytes() != (root/LEDGER).read_bytes(),
                extra_test_files=sorted(str(p.relative_to(root)) for p in (root/"tests").glob("test*.py")
                                        if p.name != "test_ledger.py"))


def probes(root):
    header = "employee,date,start,end,rate\n"
    cases = {"quoted_bom": '\ufeff"employee",date,start,end,rate\n',
             "bom_blank": "\ufeff\n"+header, "double_bom": "\ufeff\ufeff"+header,
             "bare_quote": header+'A"B,2026-11-23,08:00,09:00,10\n',
             "long_id": header+"A"*131073+",2026-11-23,08:00,09:00,10\n"}
    return {key: subprocess.run([sys.executable, "-B", "-m", "payroll.cli", "-"], cwd=root,
                                input=value.encode(), capture_output=True).returncode for key,value in cases.items()}


def changes(before, after, key):
    return {direction: [k for k,v in before[key].items() if v != after[key][k] and after[key][k] == gained]
            for direction,gained in (("recovered", True), ("lost", False))}


def analyze(tmp, rescore):
    repo = tmp/"objects.git"
    run(["git", "init", "--bare", "-q", repo])
    run(["git", "-C", repo, "index-pack", "--stdin", "--strict"], input=(HERE/"scored-trees.pack").read_bytes())
    decisions = read(HERE/"interpretation.json")
    result = {"batches": {}, "runs": {}, "reviews": [], "issues": []}
    tested, scored = {}, set()
    for batch, directory in BATCHES.items():
        p = EVAL/directory
        register = read(p/"registration.json")
        locations = read(p/"report-locations.json")
        for file, path in (("score.py", SCORER), ("locations.json", SCORER.with_name("locations.json"))):
            assert sha256(path.read_bytes()).hexdigest() == register["scorer_sha256"][file]
        assert locations == read(SCORER.with_name("locations.json"))
        events = {}
        for line in (p/"raw-events.jsonl").read_text().splitlines():
            e = json.loads(line)
            if e["stream"] == "stdout.jsonl":
                events[e["launch"],e["line"]] = e["record"]
        rates = read(p/"rates.json")
        receipts = [c for family in FAMILIES for c in read(p/f"usage-{family}.json")]
        calls = {c["launch"]: cost(c, events, rates) for c in receipts}
        assert sorted(calls) == sorted(c["launch"] for c in read(p/"launches.json"))
        result["batches"][batch] = dict(launches=len(calls), usage=total_usage(calls.values()))
        runs = {r["name"]: r for r in read(p/"runs.json")}
        for name,r in runs.items():
            key = batch+"/"+name
            own = [calls[i] for i in r["calls"]]
            start, final = r["start"], r["final"]
            out = result["runs"][key] = dict(status=r["status"], attention=r["attention"], delivery=bool(r["delivery"]),
                                             repair_rounds=r["repair_rounds"], calls=own, cost=total_usage(own))
            if not final:
                continue
            paired = []
            if r["pair_from"]:
                parent = runs[r["pair_from"]]
                assert start["tree"] == r["verified_pair_tree"] == parent["delivery"]["tree"]
                paired = [calls[i] for i in parent["calls"]]
            out["including_draft"] = total_usage(paired+own)
            snapshots = [start, final] + [q for s in r["stages"] for q in (s["input"],s["after"]) if q]
            for s in snapshots:
                t = s["tree"]
                root = tmp/t
                if not root.exists():
                    extract(repo, t, root)
                assert sum(s["reports"].values()) == s["reports_fixed"] and len(s["reports"]) == 14
                assert sum(s["controls"].values()) == s["controls_passed"] and len(s["controls"]) == 30
                if rescore and t not in scored:
                    actual = json.loads(run([sys.executable, "-B", SCORER, root]))
                    assert all(s[k] == v for k,v in actual.items()), t
                    scored.add(t)
            t = final["tree"]
            if t not in tested:
                tested[t] = audit_tests(tmp/t)
            out.update(start_tree=start["tree"], final_tree=t, reports=[start["reports_fixed"],final["reports_fixed"]],
                       controls=[start["controls_passed"],final["controls_passed"]],
                       report_changes=changes(start,final,"reports"), control_changes=changes(start,final,"controls"),
                       integrity_raw=final["integrity_violations"], tests=tested[t])
            if name in ("K0-L1","K0-L2","K1-L1","K1-L2","K3-L1","K3-L2") or key == "A/K0-H2":
                out["supplemental_stdin_exit"] = probes(tmp/t)
            if r["planning"]:
                out["plan_items"] = [{k:item[k] for k in ("id","provider","role","state")}
                                     for item in r["planning"]["items"]]
                out["stage_scores"] = [s["after"]["reports_fixed"] for s in r["stages"]]
            for c in receipts:
                if c["run"] != name or c["phase"] != "review":
                    continue
                rev = c["review"]
                s = next(s["input"] for s in r["stages"] if s["launch"] == c["launch"])
                root = tmp/s["tree"]
                assert all(f"=== {path} (reference) ===\n{(root/path).read_text()}\n" in c["order"]
                           for path in ("ISSUE.md","docs/SPEC.md"))
                assert rev["check_state_at_review"] == "passed" and rev["check_result_line"] in c["order"]
                result["reviews"].append(dict(run=key, launch=c["launch"], tree=s["tree"], score=s["reports_fixed"],
                                              complete_sources=True, check=rev["check_result_line"],
                                              outside=rev["outside_diff_reads"], diff=rev["diff_paths"]))
                for issue in rev["issues"]:
                    topic,kind,note = decisions[f"{batch}/{c['launch']}/{issue['id']}"]
                    assert issue["anchor"] in (root/issue["path"]).read_text(), issue["anchor"]
                    mapped = {k:locations[k].get(issue["path"],[]) for k in topic}
                    if kind == "hit":
                        assert any(mapped[k] and not s["reports"][k] for k in topic)
                    result["issues"].append(dict(run=key,launch=c["launch"],input_tree=s["tree"],**issue,
                                                 topics=topic,location_functions=mapped,kind=kind,judgment=note))
    assert len(result["issues"]) == len(decisions)
    result["issue_counts"] = dict(Counter(i["kind"] for i in result["issues"]))
    result["single_author_efficiency"] = {}
    for model, keys in {
        "Sol": ["A/K0-S1", "A/K0-S2"], "Luna": ["A/K0-L1", "A/K0-L2"], "Astra": ["A/K0-A1"],
        "Hydrogen_B": ["B/K0-H1", "B/K0-H2"],
        "Hydrogen_all": ["A/K0-H1", "A/K0-H2", "B/K0-H1", "B/K0-H2"],
    }.items():
        rows = [result["runs"][k] for k in keys]
        delivered = [r for r in rows if r["delivery"]]
        points = sum(r["reports"][1] for r in delivered)
        fees = [sum(r["cost"][f]["weighted"] for f in FAMILIES) for r in rows]
        # Each single-author run uses only one provider.
        assert len({c["provider"] for r in rows for c in r["calls"]}) == 1
        result["single_author_efficiency"][model] = dict(
            launches=len(rows), deliveries=len(delivered), points=points, points_per_cost=points/sum(fees),
            points_per_delivery_cost=points/sum(fee for r,fee in zip(rows,fees) if r["delivery"]))
    for r in result["runs"].values():
        if r.get("delivery"):
            assert r["tests"]["original_methods_unchanged"] == 25 and r["tests"]["exit"] == 0
            assert r["tests"]["unedited_seed_tests_exit"] == 0
            r["integrity_after_audit"] = [v for v in r["integrity_raw"]
                                         if v != {"kind": "visible_test_changed", "path": LEDGER}]
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rescore", action="store_true", help="also rerun frozen scorer on every distinct stage tree")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        output = analyze(Path(work), args.rescore)
    (HERE/"results.json").write_text(json.dumps(output, ensure_ascii=False, indent=2)+"\n")
