"""Validate the actual Hub route without changing the CLI arguments or order."""
import json
import re


def validate_order(run, provider, args, prompt, stage):
    spec = json.loads((run / "input.json").read_text())
    roles = spec["roles"]
    read_only = stage == "plan" or stage.startswith("review-")
    if stage == "plan":
        if spec["unit"] != "K4":
            raise ValueError("planning is registered only for K4")
        name = "lead"
    elif stage.startswith("review-"):
        if int(stage.rsplit("-", 1)[1]) > spec["review_rounds"]:
            raise ValueError("review round exceeds the registered limit")
        name = "review"
    elif stage.startswith("revise-"):
        name = "review" if spec["reviewer_revises"] else "lead"
    else:
        match = re.search(r"^Requirement revision \d+, plan \d+\. Role: (\w+)\.\nAssignment: (.*)$", prompt, re.M)
        if match is None:
            raise ValueError("could not identify the Hub author role")
        name = match[1]
        if match[2].startswith("修复“"):
            stage = "repair"
            if spec["unit"] != "K4" and name != "lead":
                raise ValueError("command repair must return to the registered author")
        elif spec["pair"] or name == "review":
            raise ValueError("unexpected new author call")
    role = roles.get(name)
    if not role or provider != role["provider"] or args[args.index("--model") + 1] != role["model"]:
        raise ValueError(f"unexpected route for {run.name}/{stage}/{name}")
    if spec["unit"] == "K4" and stage not in ("plan", "repair") and not stage.startswith(("review-", "revise-")):
        # The planner may assign a read-only item (empty write scope); the engine then launches it read-only.
        sandbox = args[args.index("--mode") + 1] if provider == "agy" else args[args.index("--sandbox") + 1]
        read_only = sandbox in ("plan", "read-only")
    if provider == "agy":
        policy = json.loads(args[args.index("--settings") + 1])
        mode = args[args.index("--mode") + 1]
        if "--sandbox" not in args or mode != ("plan" if read_only else "accept-edits"):
            raise ValueError("unexpected Antigravity mode or sandbox flags")
        if read_only and not {"command(*)", "write_file(*)", "mcp(*)",
                              "execute_url(*)", "download_url(*)"} <= set(policy["permissions"]["deny"]):
            raise ValueError("Antigravity read-only deny list is missing")
    elif args[args.index("--sandbox") + 1] != ("read-only" if read_only else "workspace-write"):
        raise ValueError("unexpected Codex sandbox")
    return stage, role, spec["launch_cap"]
