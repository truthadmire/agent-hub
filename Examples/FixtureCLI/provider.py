#!/usr/bin/env python3
"""Offline provider double. Invoked only through copies installed by HubSmoke."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time
import uuid


def emit(data):
    print(json.dumps(data, ensure_ascii=False), flush=True)


def complete(text):
    if provider == "codex":
        emit({"type": "item.completed", "item": {"id": "answer", "type": "agent_message", "text": text}})
        emit({"type": "turn.completed", "usage": {"input_tokens": 33, "output_tokens": 12}})
    elif provider == "agy":
        emit({"event": "result", "result": {"conversation_id": session_id, "status": "SUCCESS",
                                           "response": text, "usage": {"input_tokens": 33, "output_tokens": 12}}})
    else:
        emit({"type": "status", "phase": "turn_end", "reason": {"kind": "completed"}})
        emit({"type": "final", "text": text})


def item(identifier, role, filename, dependencies=()):
    return {"id": identifier, "title": identifier, "role": role,
            "dependencies": list(dependencies), "inputs": ["Field Notes API contract in README.md"],
            "deliverables": [filename], "readScope": ["."], "writeScope": [filename]}


bin_dir = Path(__file__).resolve().parent
root = bin_dir.parent.parent
config = json.loads((bin_dir.parent / "fixture.json").read_text())
cwd = Path.cwd().resolve()
if not cwd.is_relative_to((root / "managed").resolve()) or not (cwd / ".git").is_file():
    sys.exit("Fixture CLI requires a HubSmoke-managed linked worktree")
provider = Path(sys.argv[0]).name
scenario = config["scenario"]
raw = sys.stdin.read()
prompt = json.loads(raw)["message"]["content"] if provider == "agy" else raw
session_id = str(uuid.uuid4())
if provider == "codex":
    emit({"type": "thread.started", "thread_id": session_id})
elif provider == "agy":
    emit({"event": "init", "conversation_id": session_id})
else:
    emit({"type": "session", "sessionId": "session-" + session_id})

DRAFT = """# 雨季的菜市场

城南的菜市场在雨季最热闹。早上五点，摊主们就把蓝色塑料布撑起来，雨水顺着布角滴进脚边的铁桶，叮叮当当响成一片。

卖豆腐的老陈在这里干了三十年。他说，下雨天豆腐卖得比晴天好，因为大家不愿意走远，顺手就在门口买了。

## 摊位

鱼摊在最里面，地面总是湿的。卖菜的阿姨把青菜一捆捆码好，喷一层水，看起来格外新鲜。

市场在 1998 年翻修过一次，之后再没变过。其实变化很大，去年又加了顶棚。

## 傍晚

傍晚收摊的时候，雨通常会停。老陈把剩下的豆腐分给隔壁摊，说明天还会再来。
"""

REVISED = """# 雨季的菜市场

城南的菜市场在雨季最热闹。早上五点，摊主们就把蓝色塑料布撑起来，雨水顺着布角滴进脚边的铁桶。

卖豆腐的老陈在这里干了二十年。他说，下雨天豆腐卖得比晴天好，因为大家不愿意走远，顺手就在门口买了。

## 摊位

鱼摊在最里面，地面总是湿的。卖菜的阿姨把青菜一捆捆码好，喷一层水。她不吆喝，熟客来了就直接装袋，零头从来不收。

市场在 1998 年翻修过一次。去年又加了顶棚，雨天其实不用再撑塑料布，但很多摊主还是习惯先把布支起来。

## 傍晚

傍晚收摊的时候，雨通常会停。老陈把剩下的豆腐分给隔壁摊，说明天还会再来。
"""

ROUND1 = {"verdict": "revise", "summary": "有两处事实与结构问题需要先改，摊位一节可以再充实。", "issues": [
    {"id": "R1-1", "severity": "must", "path": "chapters/01.md", "anchor": "干了三十年",
     "problem": "与原稿和采访记录不一致：老陈在这里干了二十年。", "suggestion": "改回二十年。"},
    {"id": "R1-2", "severity": "must", "path": "chapters/01.md", "anchor": "之后再没变过。其实变化很大",
     "problem": "前后矛盾：上一句说再没变过，下一句又说变化很大。", "suggestion": "删去“之后再没变过”，直接写翻修后和去年的变化。"},
    {"id": "R1-3", "severity": "should", "path": "chapters/01.md", "anchor": "看起来格外新鲜",
     "problem": "摊位一节只有两笔概括，缺少一个具体的人或动作。", "suggestion": "补一个摊主的具体习惯。"},
    {"id": "R1-4", "severity": "nit", "path": "chapters/01.md", "anchor": "叮叮当当响成一片",
     "problem": "拟声略显用力，与 brief 要求的克制语气不太一致。"}]}

ROUND2 = {"verdict": "pass", "summary": "两处必改问题已解决，可以进入验收。", "resolved": ["R1-1", "R1-2", "R1-3"], "issues": [
    {"id": "R2-1", "severity": "should", "path": "chapters/01.md", "anchor": "说明天还会再来",
     "problem": "结尾“说明天还会再来”的主语可以更清楚。", "suggestion": "写明是老陈对隔壁摊说的。"}]}

if scenario == "review" and "You are the planning lead" in prompt:
    plan = {"goal": "扩写《雨季的菜市场》", "interfaces": [], "checks": [], "questions": [], "acceptance": [],
            "items": [{"id": "draft", "title": "扩写正文", "role": "lead", "dependencies": [],
                       "inputs": ["brief.md", "notes/interview.md"], "deliverables": ["chapters/01.md"],
                       "readScope": ["."], "writeScope": ["chapters"]}]}
    complete(json.dumps(plan, ensure_ascii=False))
elif scenario == "review" and "review gate, round" in prompt:
    # Like the real read-only adapter, a shell command is refused; the reviewer still answers.
    if provider == "agy":
        emit({"event": "step_update", "step_update": {"step_type": "tool", "step_index": 1, "conversation_id": session_id,
              "tool_name": "run_command", "state": "ERROR",
              "tool_info": {"error": {"type": "TOOL_ERROR", "message": "permission denied by policy command(*)"}}}})
    if ("```diff" not in prompt and "=== chapters/01.md ===" not in prompt) or "run `git" in prompt:
        sys.exit("The review work order must carry the change instead of asking for git commands")
    if "review gate, round 1." in prompt:
        complete("我对照 brief 和采访记录读完了改动。\n" + json.dumps(ROUND1, ensure_ascii=False))
    else:
        if "干了二十年" not in prompt or "干了三十年" not in prompt:
            sys.exit("The re-review diff must show this round's change")
        complete("复审只看了本轮差异。\n" + json.dumps(ROUND2, ensure_ascii=False))
elif scenario == "review" and "Agent Hub revision order" in prompt:
    Path("chapters/01.md").write_text(REVISED)
    complete("R1-1：改回二十年。\nR1-2：删去前后矛盾的句子，改写为去年的变化。\nR1-3：补了卖菜阿姨的习惯。\nR1-4：删去拟声。")
elif scenario == "review":
    Path("chapters/01.md").write_text(DRAFT)
    complete("已按 brief 扩写 chapters/01.md，补上摊位和傍晚两节。")
elif "You are the planning lead" in prompt:
    plan = {"goal": "Add photo category filters, pagination and an empty state.",
            "interfaces": ["Filter before paginating. Return items, page, pages and total."],
            "checks": ["Run the Python suite."], "questions": [], "acceptance": [],
            "items": [item("catalogue", "backend", "catalog.py"), item("filters", "frontend", "page.py"),
                      item("contract-tests", "test", "tests/test_filter.py", ["catalogue", "filters"])]}
    complete(json.dumps(plan))
elif scenario == "gallery":
    targets = {"codex": "catalog.py", "agy": "page.py", "dsh": "tests/test_filter.py"}
    path = targets[provider]
    # The test worker checks that both dependency changes reached its own baseline.
    if provider == "dsh" and ("selected[start:" not in Path("catalog.py").read_text()
                              or "Apply filter" not in Path("page.py").read_text()):
        sys.exit("The test worker received an incomplete dependency baseline")
    if provider in {"codex", "agy"}:
        rendezvous = bin_dir.parent
        (rendezvous / ("ready-" + provider)).touch()
        other = "agy" if provider == "codex" else "codex"
        deadline = time.monotonic() + 15
        while not (rendezvous / ("ready-" + other)).exists():
            if time.monotonic() > deadline:
                sys.exit("Parallel workers never overlapped")
            time.sleep(.05)
    shutil.copyfile(bin_dir.parent / "solution" / path, cwd / path)
    complete("Offline fixture wrote " + path)
elif scenario in {"cancel", "restart", "pause"} and not (bin_dir.parent / "interrupted").exists():
    Path("status.txt").write_text("partial\n")
    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(45)"])
    (bin_dir.parent / "interrupted").write_text(str(child.pid))
    child.wait()
    complete("Late fixture result")
elif scenario == "auth":
    print("Unauthenticated: sign in before continuing", file=sys.stderr)
    sys.exit(1)
elif scenario == "protocol":
    print('{"type":"item.started",broken', flush=True)
elif scenario == "quota" and provider == "codex":
    Path("status.txt").write_text("partial-quota\n")
    print("429 rate limit; retry later", file=sys.stderr)
    sys.exit(1)
else:
    if scenario in {"pause", "restart", "quota"}:
        required = "partial-quota\n" if scenario == "quota" else "partial\n"
        if Path("status.txt").read_text() != required:
            sys.exit("Saved partial file was missing in the replacement attempt")
    should_fail = scenario == "stalled" or (scenario == "repair" and
        not (bin_dir.parent / "first-edit").exists())
    result = "wrong" if should_fail else "verified"
    Path("status.txt").write_text(result + "\n")
    (bin_dir.parent / "first-edit").touch()
    complete("Fixture reports that the task is complete")
