"""Offline stream substitute used by stage2-run.sh --dry-run."""
import json
import os
import sys
from pathlib import Path

from quota_capture import stage_of

provider, *args = sys.argv[1:]
raw = sys.stdin.read()
order = json.loads(raw)["message"]["content"] if provider == "agy" else raw
stage = stage_of(order)
run = next(p for p in Path.cwd().parents if (p / "input.json").is_file())
article = Path("chapters/01.md")
review = stage.startswith("review-")
denied = os.environ["STAGE2_FIXTURE"] == "permission" and run.name == "S1b-1"
model = args[args.index("--model") + 1]


def emit(data):
    print(json.dumps(data, ensure_ascii=False), flush=True)


if provider == "agy":
    expected = "plan" if review else "accept-edits"
    assert "--sandbox" in args and args[args.index("--mode") + 1] == expected
    overrides = json.loads(args[args.index("--settings") + 1])
    assert str(Path.cwd().resolve()) in overrides["trustedWorkspaces"]
    if review:
        assert "write_file(*)" in overrides["permissions"]["deny"]
    else:
        assert overrides.get("toolPermission") == "proceed-in-sandbox"

handled = run.name != "C5-S1" and stage == "review-1"
answer = "已处理测试稿件。"
if review:
    verdict = "revise" if handled else "pass"
    issues = []
    if handled:
        anchor = next(line[:20] for line in article.read_text().splitlines() if line and not line.startswith("#"))
        issues = [dict(id="R1-1", severity="must", path=str(article), anchor=anchor,
                       problem="替身用于验证修改调度。", suggestion="订正一处图签。")]
    # The pass resolving the prior issue exercises the second-round gate.
    resolved = ["R1-1"] if stage == "review-2" else []
    answer = json.dumps(dict(verdict=verdict, summary="替身审查", issues=issues, resolved=resolved), ensure_ascii=False)
elif not denied:
    text = article.read_text()
    # Record a real on-disk change for the Engine integration code.
    extra = "替身初稿。" if stage == "draft" else "替身修改稿。"
    article.write_text(text + "\n" + extra + "\n")

if provider == "agy":
    emit(dict(event="init", init=dict(model=model)))
    tool = dict(name="run_command" if denied else "read_file", parameters={"Path": str(article)})
    if denied:
        tool["error"] = dict(type="permission_denied", message="Command permission was denied")
    emit(dict(event="step_update", step_update=dict(step_index=1, step_type="tool",
                state="ERROR" if denied else "DONE", tool_info=tool)))
    emit(dict(event="result", result=dict(status="SUCCESS", response=answer,
                usage=dict(input_tokens=10, cache_read_tokens=20, output_tokens=3, total_tokens=13))))
else:
    if not review:
        emit(dict(type="item.completed", item=dict(id="item_0", type="file_change",
                                                  changes=[dict(path=str(article), kind="update")])))
    emit(dict(type="item.completed", item=dict(id="item_1", type="agent_message", text=answer)))
    emit(dict(type="turn.completed", usage=dict(input_tokens=15, cached_input_tokens=10, output_tokens=3)))
