"""Capture official CLI streams in a private temporary lab. No paid providers or fallbacks."""
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PROBES = {"codex": [["--version"], ["exec", "--help"], ["login", "status"]],
          "agy": [["--version"], ["--help"], ["models"]]}
LIMIT = 30


def launch_limit(lab):
    if (lab / "stage3-plan.json").is_file():
        return min(52, json.loads((lab / "stage3-plan.json").read_text())["launch_limit"])
    if (lab / "stage2-plan.json").is_file():
        return min(50, json.loads((lab / "stage2-plan.json").read_text())["launch_limit"])
    if (lab / "stage1-authors").is_file():
        return 16
    if (lab / "economy-pair").is_file():
        return 30
    return 45 if (lab / "review-loop-rerun").is_file() else LIMIT


def jsonfile(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def labdir(path):
    path = Path(path).resolve()
    if path.parent != Path(tempfile.gettempdir()).resolve() or not path.name.startswith("agenthub-quota."):
        raise ValueError("expected a new agenthub-quota.* directory directly under TMPDIR")
    return path


def reserve(lab, record):
    with (lab / "launches.jsonl").open("a+") as ledger:
        fcntl.flock(ledger, fcntl.LOCK_EX)
        ledger.seek(0)
        rows = [json.loads(line) for line in ledger]
        limit = launch_limit(lab)
        if len(rows) >= limit:
            raise RuntimeError(f"{limit} CLI starts already reserved")
        registration = next((lab / name for name in ("stage3-plan.json", "stage2-plan.json")
                             if (lab / name).is_file()), None)
        if registration:
            plan = json.loads(registration.read_text())
            run = record.get("run")
            unit = next((u for u in plan["units"] if any(r["id"] == run for r in u["runs"])), None)
            if unit is None:
                raise ValueError("CLI start is outside the registered evaluation runs")
            if (sum(row.get("run") == run for row in rows) >= min(unit["per_run_limit"], record.get("run_cap", unit["per_run_limit"]))
                    or sum(row.get("unit") == unit["id"] for row in rows) >= unit["launch_limit"]):
                raise RuntimeError(f"Evaluation reservation exhausted for {run}")
            record["unit"] = unit["id"]
        record.update(launch=len(rows) + 1, started_unix=time.time())
        ledger.write(json.dumps(record, ensure_ascii=False) + "\n")
        ledger.flush()
        os.fsync(ledger.fileno())
    return record["launch"]


def isolated_env(lab, provider):
    env = {k: os.environ[k] for k in ("PATH", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "SHELL", "TZ") if k in os.environ}
    # Use throwaway homes for history, logs, databases and generated settings. The agy
    # OAuth connection uses the signed-in user's Keychain through the official binary.
    home = lab / "private" / provider
    home.mkdir(parents=True, exist_ok=True, mode=0o700)
    env["HOME"] = str(home)
    if provider == "codex":
        cli = home / ".codex"
        cli.mkdir(exist_ok=True, mode=0o700)
        target = cli / "auth.json"
        if not target.exists():
            auth = json.loads((Path.home() / ".codex/auth.json").read_text())
            if auth.get("auth_mode") != "chatgpt" or not auth.get("tokens"):
                raise ValueError("existing ChatGPT subscription login required")
            # Only OAuth login fields. Never transfer keys, config, MCP or user sessions.
            with open(target, "x", opener=lambda p, f: os.open(p, f, 0o600)) as out:
                json.dump({k: auth[k] for k in ("auth_mode", "tokens", "last_refresh") if k in auth}, out)
        env["CODEX_HOME"] = str(cli)
    else:
        settings = Path.home() / ".gemini/antigravity-cli/settings.json"
        saved = json.loads(settings.read_text()) if settings.exists() else {}
        if saved.get("modelProvider") or saved.get("auth", {}).get("type") in ("gemini-api-key", "agent-platform", "oauth-business"):
            raise ValueError("existing personal Antigravity subscription required")
        # An empty home has unspecified auth mode even when the user is logged in.
        # Carry the official nonsecret consumer onboarding receipt and installation
        # marker. Keychain access remains inside agy. No account secret is exported.
        state = home / ".gemini/antigravity-cli"
        for relative in ("cache/onboarding.json", "installation_id"):
            source = settings.parent / relative
            dest = state / relative
            if source.is_file():
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, dest)
        # macOS security lookup in a blank HOME has no default keychain. These
        # are references, never copies. Seatbelt allows writes only under TMPDIR,
        # excluding the original targets. No keychain contents pass through Python.
        for relative in ("Library/Preferences/com.apple.security.plist", "Library/Keychains/login.keychain-db"):
            source = Path.home() / relative
            dest = home / relative
            if source.is_file() and not dest.exists():
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.symlink_to(source)
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "1"
    return env


def executable_args(provider, binary, args, lab):
    if provider != "agy":
        return [binary, *args]
    # The subscription CLI can consult its existing profile, but cannot persist
    # files in it. /dev is needed for stdout pipes and /dev/null.
    temp = str(lab.parent.resolve())
    profile = '(version 1)(allow default)(deny file-write*)(allow file-write* (subpath ' + json.dumps(temp) + ') (subpath "/dev") (literal "/dev/null"))'
    return ["/usr/bin/sandbox-exec", "-p", profile, binary, *args]


def probe(lab, provider, args):
    if any((lab / name).is_file() for name in ("stage2-plan.json", "stage3-plan.json")):
        raise ValueError("This evaluation does not run CLI probes")
    if (lab / "economy-pair").is_file() and provider != "codex":
        raise ValueError("the economy experiment permits only the Codex subscription")
    cache = lab / "probes"
    cache.mkdir(exist_ok=True)
    prefix = cache / (provider + "_" + "_".join(a.strip("-") for a in args))
    if (prefix.with_suffix(".json")).exists():
        saved = json.loads(prefix.with_suffix(".json").read_text())
        if saved["exit"] == 0:
            return saved
    binary = shutil.which(provider)
    if not binary:
        raise ValueError("missing " + provider)
    env = isolated_env(lab, provider)
    n = reserve(lab, {"provider": provider, "stage": "probe", "argv": args})
    begin = time.monotonic()
    try:
        p = subprocess.run(executable_args(provider, binary, args, lab), stdin=subprocess.DEVNULL, capture_output=True, env=env, cwd=lab, timeout=60)
        stdout, stderr, code = p.stdout, p.stderr, p.returncode
    except subprocess.TimeoutExpired as exc:
        stdout, stderr, code = exc.stdout or b"", exc.stderr or b"", 124
    saved = dict(launch=n, exit=code, seconds=time.monotonic()-begin, stdout=stdout.decode(errors="replace"), stderr=stderr.decode(errors="replace"))
    jsonfile(prefix.with_suffix(".json"), saved)
    jsonfile(cache / ("launch-%02d.json" % n), saved)
    return saved


def stage_of(prompt):
    if prompt.startswith("You are the planning lead"):
        return "plan"
    if prompt.startswith("Agent Hub work order"):
        return "draft"
    match = re.match(r"Agent Hub (review gate, round |revision order, after review round )(\d+)", prompt)
    if not match:
        raise ValueError("unexpected work order, stopping before launch")
    return ("review-" if match[1].startswith("review gate") else "revise-") + match[2]


def expanded(prompt, stage, run, cwd):
    # Experiment C only. Planning and draft already explicitly require reading all sources
    # in both arms. Keep review schema, severity, scope, role, and permissions unchanged.
    if stage in ("plan", "draft"):
        return prompt
    text = re.sub(r"This is a re-review\. Read only what changed since the last review: run `git diff [^`]+` in this repository\.",
                  "This is a re-review. Check every prior issue and re-read the entire manuscript.", prompt)
    text = re.sub(r"The complete change is in the patch file [^\n]+", "Review the entire current manuscript.", text)
    text = re.sub(r"Requirement revision (\d+)\. Goal \(for reference\): [^\n]*", r"Requirement revision \1.", text)
    source = ["Full user request:\n" + (run / "goal.txt").read_text()]
    for path in ("brief.md", "notes/interview.md", "chapters/01.md"):
        source.append(path + "\n" + (cwd / path).read_text())
    review = run / "last-review.txt"
    if review.exists() and stage != "review-1":
        source.append("Complete previous review:\n" + review.read_text())
    extra = "\n\nManually forwarded context. Read all three files in the workspace in full before acting.\n" + "\n\n".join(source)
    marker = "\nEnd your final reply"
    if marker in text:
        return text.replace(marker, extra + marker, 1)
    return text + extra


def rerun_full_context(prompt, stage, run, cwd):
    if stage in ("plan", "draft"):
        return prompt
    # Keep the gate's protocol, permissions and previous issue IDs. Substitute the
    # full forwarding for the narrow evidence, including the new embedded patch.
    text = prompt.replace("Agent Hub has put the change you need to judge below. Open a file only when you need context the change does not show.",
                          "The complete editorial materials follow below.")
    text = re.sub(r"Judge only what changed since round (\d+); the diff below covers exactly that\.",
                  r"Review the whole manuscript, including the issues from round \1.", text)
    text = re.sub(r"\n(?:The change \(unified diff\):|The change is too large to include in full\.[^\n]*)\n```diff\n.*?\n```(?=\n|$)", "", text, count=1, flags=re.S)
    sources = ["Complete user request:\n" + (run / "goal.txt").read_text()]
    for path in ("brief.md", "notes/interview.md", "chapters/01.md"):
        sources.append(path + "\n" + (cwd / path).read_text())
    if stage != "review-1":
        sources.append("Complete previous review:\n" + (run / "last-review.txt").read_text())
    context = "\n\nRead all three files in the workspace in full again before acting.\n" + "\n\n".join(sources)
    before, marker, after = text.partition("\nEnd your final reply")
    return before + context + marker + after


def run_cli(lab, run, provider, args):
    stage2 = (lab / "stage2-plan.json").is_file()
    stage3 = (lab / "stage3-plan.json").is_file()
    if (lab / "economy-pair").is_file() and provider != "codex":
        raise ValueError("the economy experiment permits only the Codex subscription")
    if args in PROBES[provider]:
        if stage2 or stage3:
            raise ValueError("This evaluation does not run CLI probes")
        name = provider + "_" + "_".join(a.strip("-") for a in args)
        saved = json.loads((lab/"probes"/(name+".json")).read_text())
        sys.stdout.write(saved["stdout"])
        sys.stderr.write(saved["stderr"])
        return saved["exit"]
    if provider == "codex" and not ("exec" in args and 'forced_login_method="chatgpt"' in args):
        raise ValueError("expected subscription-only Codex invocation")
    if provider == "agy" and not ("--settings" in args and json.loads(args[args.index("--settings")+1]).get("modelProvider") == ""):
        raise ValueError("expected personal agy account")
    cwd = Path.cwd()
    if not cwd.resolve().is_relative_to(run.resolve()):
        raise ValueError("worktree outside the temporary run")
    raw = sys.stdin.buffer.read()
    message = json.loads(raw) if provider == "agy" else None
    prompt = message["message"]["content"] if message else raw.decode()
    stage = stage_of(prompt)
    if stage2:
        spec = json.loads((run / "input.json").read_text())
        routes = {"draft": spec["lead"]} if spec["pair"] is None else {}
        if spec["review"]:
            routes["review-1"] = spec["review"]
            routes["revise-1"] = spec["review"] if spec["reviewer_revises"] else spec["lead"]
            if not spec["reviewer_revises"]:
                routes["review-2"] = spec["review"]
        role = routes.get(stage)
        if role is None:
            raise ValueError(f"unexpected Stage 2 work order: {stage}")
        if provider != role["provider"] or args[args.index("--model") + 1] != role["model"]:
            raise ValueError(f"unexpected Stage 2 route for {run.name}/{stage}")
        review = stage.startswith("review-")
        if provider == "agy":
            # Run outside any outer sandbox with the exact arguments Agent Hub produced, so the
            # measurement reflects production tool permissions (--sandbox, proceed-in-sandbox).
            if "--sandbox" not in args or args[args.index("--mode") + 1] != ("plan" if review else "accept-edits"):
                raise ValueError("unexpected Antigravity mode or sandbox flags")
    if (lab / "stage1-authors").is_file():
        spec = json.loads((run / "input.json").read_text())
        if stage != "draft" or provider != spec["provider"] or args[args.index("--model") + 1] != spec["model"]:
            raise ValueError("expected the registered single-author draft")
    if stage3:
        from stage3_capture import validate_order
        stage, role, cap = validate_order(run, provider, args, prompt, stage)
    original = prompt
    if run.name.split("-")[0] == "C":
        forward = rerun_full_context if (lab / "review-loop-rerun").is_file() else expanded
        prompt = forward(prompt, stage, run, cwd)
    if message:
        message["message"]["content"] = prompt
        raw = (json.dumps(message, ensure_ascii=False)+"\n").encode()
    else:
        raw = prompt.encode()
    settings = json.loads((lab/"settings.json").read_text())
    binary = settings["executables"][provider]
    simulated = (stage2 or stage3) and settings["simulated"]
    env = ({"PATH": os.defpath, "TMPDIR": str(lab.parent), "STAGE2_FIXTURE": settings["fixture"]}
           if simulated else isolated_env(lab, provider))
    record = dict(provider=provider, stage=stage, run=run.name)
    if stage2 or stage3:
        record.update(model=role["model"], simulated=simulated)
    if stage3:
        record["run_cap"] = cap
    n = reserve(lab, record)
    folder = run / ("call-%02d" % n)
    folder.mkdir()
    (folder/"order.txt").write_text(prompt)
    if original != prompt:
        (folder/"engine-order.txt").write_text(original)
    meta = dict(launch=n, stage=stage, provider=provider, argv=args, cwd=str(cwd), run=run.name, started_unix=time.time())
    if stage3:
        meta["input_commit"] = subprocess.check_output(
            ["/usr/bin/git", "rev-parse", "HEAD"], cwd=cwd, text=True).strip()
    jsonfile(folder/"meta.json", meta)
    begin = time.monotonic()
    # Hub receives the original bytes. The supervisor controls this process group.
    if simulated:
        command = [sys.executable, "-B", binary, provider, *args]
    elif (stage2 or stage3) and provider == "agy":
        command = [binary, *args]
    else:
        command = executable_args(provider, binary, args, lab)
    proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    import threading
    def tee(stream, log, dest):
        with log.open("wb") as file:
            while chunk := os.read(stream.fileno(), 65536):
                file.write(chunk)
                file.flush()
                dest.write(chunk)
                dest.flush()
    threads = [threading.Thread(target=tee, args=(stream, folder/name, dest)) for stream,name,dest in (
        (proc.stdout,"stdout.jsonl",sys.stdout.buffer),(proc.stderr,"stderr.txt",sys.stderr.buffer))]
    for thread in threads:
        thread.start()
    try:
        proc.stdin.write(raw)
        proc.stdin.close()
    except BrokenPipeError:
        pass
    code = proc.wait()
    for thread in threads:
        thread.join()
    meta.update(exit=code, seconds=time.monotonic()-begin)
    if stage2 or stage3:
        jsonfile(folder/"meta.pending", meta)
        (folder/"meta.pending").replace(folder/"meta.json")
    else:
        jsonfile(folder/"meta.json", meta)
    if stage.startswith("review-") and code == 0:
        # Keep exactly the reviewer's final prose & JSON for a subsequent C forwarding.
        from quota_events import final_text
        answer = final_text(folder/"stdout.jsonl", provider)
        if answer:
            (run/"last-review.txt").write_text(answer)
    return code


def stage2_agy_args(args, read_only):
    if "--sandbox" not in args or args[args.index("--mode") + 1] != ("plan" if read_only else "accept-edits"):
        raise ValueError("unexpected Antigravity mode or sandbox flags")
    # The wrapper already runs under one Seatbelt profile. Leave --mode to
    # select the official default tool policy instead of requesting nested sandboxing.
    args = [a for a in args if a != "--sandbox"]
    settings_index = args.index("--settings") + 1
    overrides = json.loads(args[settings_index])
    # getcwd() can canonicalize /var even when Foundation's URL resolution
    # retained the original spelling. Register both for this actual worktree.
    workspace = str(Path.cwd().resolve())
    aliases = [workspace]
    if workspace.startswith("/private/var/"):
        aliases.append(workspace.removeprefix("/private"))
    overrides["trustedWorkspaces"] = list(dict.fromkeys(aliases + overrides["trustedWorkspaces"]))
    if not read_only:
        overrides.pop("toolPermission", None)
    args[settings_index] = json.dumps(overrides, ensure_ascii=False)
    return args


def stage2_agy_command(binary, args, lab, run, read_only):
    command = executable_args("agy", binary, args, lab)
    if read_only:
        command[2] += "(deny file-write* (subpath " + json.dumps(str(run.resolve())) + "))"
    return command


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1] == "probe":
        root = labdir(sys.argv[2])
        default_probes = ("codex",) if (root / "economy-pair").is_file() else PROBES
        for who in sys.argv[3:] or default_probes:
            for arguments in PROBES[who]:
                response = probe(root, who, arguments)
                display = response["stdout"] or response["stderr"]
                if arguments == ["login", "status"]:
                    display = "ChatGPT login" if "chatgpt" in display.lower() else "Subscription not verified"
                print(who, arguments, response["exit"], display[:180].strip(), flush=True)
                if response["exit"]:
                    sys.exit(1)
    else:
        directory = Path(sys.argv[2]).resolve()
        sys.exit(run_cli(labdir(directory.parent), directory, sys.argv[1], sys.argv[3:]))
