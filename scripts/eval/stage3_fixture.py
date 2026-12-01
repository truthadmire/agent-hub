"""Deterministic fake CLI stream with actual changes in Hub-managed worktrees."""
import json
import sys
from pathlib import Path

from quota_capture import stage_of
from stage3_capture import validate_order


def emit(value):
    print(json.dumps(value, ensure_ascii=False), flush=True)


def edit(path, *substitutions):
    path = Path("payroll") / f"{path}.py"
    original = text = path.read_text()
    for before, after in substitutions:
        if before in text:
            text = text.replace(before, after, 1)
    if original != text:
        path.write_text(text)


def fix_import(strip):
    edits = [("    return Shift(employee", "    if end < start:\n        end += timedelta(days=1)\n    return Shift(employee"),
             ("    try:\n        value = Decimal(field)", "    if not RATE_PATTERN.fullmatch(field):\n        raise LedgerError('invalid rate')\n    try:\n        value = Decimal(field)")]
    if strip:
        edits.append(("    return field\n", "    return field.strip()\n"))
    edit("ingest", *edits)
    edit("model", ('        if self.start.date() != self.end.date():\n            raise LedgerError("shift crosses the date boundary")\n', ''))


def fix_calendar():
    edit("calendar", ("WEEK_START = 6", "WEEK_START = 0"))
    edit("engine", ("key = shift.start.date()", "key = shift.employee"),
         ("shift.start <= previous.end", "shift.start < previous.end"))


def plan():
    return dict(goal="Implement the payroll fixes.", acceptance=[], interfaces=[], checks=[], questions=[],
                items=[dict(id=key, title=f"Fix {key}", role=role, dependencies=[], inputs=[],
                            deliverables=[f"Update {key}"], readScope=["."],
                            writeScope=[f"payroll/{name}.py" for name in files])
                       for key, role, files in (("import", "lead", ["ingest", "model"]),
                                                ("allocation", "backend", ["calendar", "engine"]))])


def review(spec, phase, order):
    for path in ("ISSUE.md", "docs/SPEC.md"):
        assert f"=== {path} (reference) ===\n{Path(path).read_text()}\n" in order
    assert "Project checks on this version, run by Agent Hub: " in order
    assert "python3 passed" in order
    first = phase == "review-1"
    path, anchor = (("payroll/ingest.py", "return field.strip()") if spec["unit"] == "K3"
                    else ("payroll/policy.py", "REGULAR_ALLOWANCE = 2399"))
    assert not first or anchor in Path(path).read_text()
    return dict(verdict="revise" if first else "pass", summary="Fixture review",
                issues=[dict(id="R1-1", severity="must", path=path, anchor=anchor,
                             problem="Fixture targeted regression", suggestion="Apply a local fix")]
                if first else [], questions=[], resolved=[] if first else ["R1-1"])


def main():
    provider, *args = sys.argv[1:]
    raw = sys.stdin.read()
    order = json.loads(raw)["message"]["content"] if provider == "agy" else raw
    run = next(path for path in Path.cwd().parents if (path / "engine.json").is_file())
    spec = json.loads((run / "input.json").read_text())
    phase, role, _ = validate_order(run, provider, args, order, stage_of(order))
    is_review = phase.startswith("review-")
    before = {p: p.read_bytes() for p in Path("payroll").glob("*.py")}
    answer = "Synthetic delivery."
    if phase == "plan":
        answer = json.dumps(plan())
    elif is_review:
        answer = json.dumps(review(spec, phase, order))
    elif phase.startswith("revise-"):
        if spec["unit"] == "K3":
            # Astra introduces a known public-test failure. Luna must fix it.
            edit("ingest", ("return field.strip()", "return field  # fixture finalization"))
        else:
            edit("policy", ("REGULAR_ALLOWANCE = 2399", "REGULAR_ALLOWANCE = 2400"))
    elif phase == "repair" and spec["id"] not in {"K0-L2"}:
        edit("ingest", ("return field  # fixture finalization", "return field.strip()"),
             ("    return field\n", "    return field.strip()\n"))
    elif phase == "draft":
        if spec["unit"] != "K4" or provider == "codex":
            fix_import(spec["id"] != "K0-L2")
        if spec["unit"] != "K4" or provider == "agy":
            fix_calendar()

    changed = [str(path) for path, body in before.items() if path.read_bytes() != body]
    if provider == "agy":
        emit(dict(event="init", init=dict(model=role["model"])))
        if is_review:
            for index, (name, state, path) in enumerate(
                    [("read_file", "DONE", "payroll/report.py"), ("command", "ERROR", "payroll/policy.py")]):
                info = dict(name=name, parameters={"Path": str(Path(path).resolve())})
                if state == "ERROR":
                    info["error"] = dict(type="permission_denied", message="Fixture permission denied")
                emit(dict(event="step_update", step_update=dict(
                    step_index=index, step_type="tool", state=state, tool_info=info)))
        emit(dict(event="result", result=dict(status="SUCCESS", response=answer, usage=dict(
            input_tokens=19, cache_read_tokens=5, output_tokens=7, total_tokens=26))))
    else:
        if changed:
            emit(dict(type="item.completed", item=dict(id="files", type="file_change",
                         changes=[dict(path=path, kind="update") for path in changed])))
        if is_review:
            emit(dict(type="item.completed", item=dict(id="read", type="command_execution",
                         command="/bin/zsh -lc 'cat payroll/report.py'", status="completed", exit_code=0)))
        emit(dict(type="item.completed", item=dict(id="response", type="agent_message", text=answer)))
        emit(dict(type="turn.completed", usage=dict(input_tokens=21, cached_input_tokens=11, output_tokens=9)))


if __name__ == "__main__":
    main()
