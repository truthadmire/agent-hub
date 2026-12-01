"""Simulated Codex for the escalation dry run: the reviewer flags and then fixes the 06:00 boundary."""
import json
import sys
from pathlib import Path

from quota_capture import stage_of
from stage3_capture import validate_order

ANCHOR = "NIGHT_END = 7 * 60"


def emit(value):
    print(json.dumps(value, ensure_ascii=False), flush=True)


def main():
    provider, *args = sys.argv[1:]
    order = sys.stdin.read()
    run = next(path for path in Path.cwd().parents if (path / "engine.json").is_file())
    phase, _, _ = validate_order(run, provider, args, order, stage_of(order))
    calendar = Path("payroll/calendar.py")
    before = calendar.read_text()
    answer = "Synthetic delivery."
    if phase == "review-1":
        assert "acceptance: failed" in order, "the failing acceptance output must reach the reviewer"
        answer = json.dumps(dict(verdict="revise", summary="Fixture review", questions=[], resolved=[], issues=[
            dict(id="R1-1", severity="must", path="payroll/calendar.py", anchor=ANCHOR,
                 problem="Night ends at 07:00; SPEC says 06:00", suggestion="Use 6 * 60")]))
    elif phase == "revise-1":
        calendar.write_text(before.replace(ANCHOR, "NIGHT_END = 6 * 60", 1))
    else:
        raise SystemExit(f"unexpected phase {phase}")
    if calendar.read_text() != before:
        emit(dict(type="item.completed", item=dict(id="files", type="file_change",
                                                   changes=[dict(path=str(calendar), kind="update")])))
    emit(dict(type="item.completed", item=dict(id="response", type="agent_message", text=answer)))
    emit(dict(type="turn.completed", usage=dict(input_tokens=21, cached_input_tokens=11, output_tokens=9)))


if __name__ == "__main__":
    main()
