"""Build the driver, stage isolated inputs and run one budgeted arm at a time."""
import argparse
import json
import os
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path
from quota_capture import jsonfile, labdir, launch_limit

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
COMMON = """为本地生活专栏校订 chapters/01.md，交付可直接刊登的中文稿。依 brief.md 维持篇幅、原有结构和克制的语气，按 notes/interview.md 核对并保留能核实的事实，解决稿件与采访的冲突，勿增加无来源的硬事实。改动限于 chapters/01.md。规划和起草阶段请完整阅读这三个文件。规划如需分工，仅安排一个 lead 写作项，审查由编辑系统负责。不要在项目中创建脚本、提交或改动其他文件。"""


def build(lab, compile_package=True):
    # SwiftPM's Xcode and native build systems put modules/objects in different places.
    if compile_package:
        subprocess.run(["swift", "build"], cwd=REPO, check=True)
    bindir = (REPO/".build/debug").resolve(strict=True)
    objects = ["HubKit", "HubGit", "HubProviders", "HubProcess", "CProcessSupport"]
    command = ["xcrun", "swiftc", "-parse-as-library", "-I", str(REPO/"Sources/CSQLite")]
    if (bindir/"HubKit.o").exists():
        maps = next((REPO/".build").rglob("GeneratedModuleMaps/CProcessSupport.modulemap"))
        command += ["-I", str(bindir), "-Xcc", "-fmodule-map-file="+str(maps)]
        command += [str(bindir/(name+".o")) for name in objects]
    else:
        command += ["-I", str(bindir/"Modules"), "-Xcc", "-fmodule-map-file="+str(bindir/"CProcessSupport.build/module.modulemap")]
        for name in objects:
            command += list(map(str, sorted((bindir/(name+".build")).glob("*.o"))))
    pending = lab/"QuotaEngine.new"
    command += [str(HERE/"QuotaEngine.swift"), "-o", str(pending)]
    subprocess.run(command, check=True)
    pending.replace(lab/"QuotaEngine")
    guard = lab/"HubProcessGuard.new"
    guard.symlink_to(bindir/"HubProcessGuard")
    guard.replace(lab/"HubProcessGuard")


def start(lab, name, archived=False):
    arm, size, rep, *extra = name.split("-")
    rerun = (lab / "review-loop-rerun").exists()
    pilot = rerun and arm == "A" and size == "long" and extra in (["pilot"], ["pilot2"])
    fixed = extra in (["fixed"], ["fixed", "edit"]) and arm in ("B", "C")
    edit_only = extra == ["fixed", "edit"]
    if arm not in ("A", "B", "C") or size not in ("short", "long") or rep not in ("1", "2", "3") or (extra and not (fixed or pilot)):
        raise ValueError("expected a run such as B-long-1 or C-short-1-fixed-edit")
    if archived and not fixed:
        raise ValueError("paired uses published fixed-error inputs only")
    settings = json.loads((lab/"settings.json").read_text())
    count = len((lab/"launches.jsonl").read_text().splitlines())
    required = 2 if fixed else (4 if rerun else 5)
    if edit_only or arm == "A":
        required = 1
    if count + required > launch_limit(lab):
        raise RuntimeError("insufficient launches for this arm")
    run = lab/name
    run.mkdir()
    source = run/"seed"
    level = 2 if (lab / "seed-level-2").exists() else 1
    if rerun and not fixed and (size == "long" or level == 2):
        from rerun_seed import make_seed
        make_seed(source, level, short=size == "short")
    else:
        shutil.copytree(REPO/"Examples/Writing/seed" if size=="short" else HERE/"long-seed", source)
    published = None
    if fixed:
        # Take the *measured* A delivery, insert exactly one time error, then give
        # the same external issue and manuscript to both arms. No replayed CLI calls.
        correct, wrong = ("五点","六点") if size=="short" else ("核查记录·出摊时间：05:00","核查记录·出摊时间：06:00")
        if archived:
            archive = REPO / "docs/evaluation/review-loop-quota-data/runs" / f"B-{size}-1-fixed.json"
            published = json.loads(archive.read_text())
            prepared = published["seed_article"]
        else:
            text = (lab / f"A-{size}-1" / "final.md").read_text()
            if text.count(correct) != 1:
                raise ValueError("time spelling is ambiguous in the new A delivery; 'paired' uses the published seed")
            prepared = text.replace(correct, wrong, 1)
        (source / "chapters/01.md").write_text(prepared)
        issue = dict(id="R1-1",severity="must",path="chapters/01.md",anchor=wrong,
                     problem="出摊时间与已核对的采访记录矛盾。",suggestion="将出摊时间改为早上五点（05:00），保留其他表述。")
        jsonfile(run/"last-review.txt",dict(verdict="revise",summary="订正出摊时间。",issues=[issue],questions=[],resolved=[]))
    git_env = {**os.environ, "GIT_AUTHOR_NAME":"Evaluation", "GIT_COMMITTER_NAME":"Evaluation",
               "GIT_AUTHOR_EMAIL":"lab@invalid", "GIT_COMMITTER_EMAIL":"lab@invalid",
               "GIT_AUTHOR_DATE":"2001-01-01T00:00:00Z", "GIT_COMMITTER_DATE":"2001-01-01T00:00:00Z",
               "GIT_CONFIG_GLOBAL":"/dev/null", "GIT_CONFIG_NOSYSTEM":"1"}
    def git(*args):
        return subprocess.check_output(["/usr/bin/git", *args], cwd=source, env=git_env, text=True).strip()
    git("init","-q","--template=","-b","main")
    git("add",".")
    tree = git("write-tree")
    if published and tree != published["tree"]:
        raise ValueError("published seed tree does not match this checkout")
    head = git("commit-tree",tree,"-m","Synthetic evaluation input")
    git("update-ref","refs/heads/main",head)
    suffix = "补上摊位和傍晚两个场景，成稿在八百字以内。" if size=="short" else "保留五节和各节两条核查记录，保持正文至少三千个汉字。"
    if rerun and not fixed and size == "long":
        suffix = "保留五节及图签、录音字幕和正文的照片回指，按约稿的刊登格式校实，正文至少三千个汉字。"
    if rerun and not fixed and size == "short" and level == 2:
        suffix = "保留五节及图签、录音字幕和正文的照片回指，按约稿的刊登格式校实，正文不超过八百个汉字。"
    (run/"goal.txt").write_text(COMMON+suffix)
    (run/"bin").mkdir()
    for provider in ("codex","agy"):
        wrapper = run/"bin"/provider
        wrapper.write_text("#!/bin/sh\nexec "+shlex.join([sys.executable,"-B",str(HERE/"quota_capture.py"),provider,str(run)])+' "$@"\n')
        wrapper.chmod(0o700)
    spec = dict(tree=tree,head=head,arm=arm,size=size,rep=int(rep),fixed=fixed,edit_only=edit_only)
    if rerun:
        spec["cohort"] = "paired" if fixed else (extra[0] if pilot else "formal")
        spec["seed_level"] = level if not fixed and (size == "long" or level == 2) else 0
    jsonfile(run/"input.json", spec)
    subprocess.run([str(lab/"QuotaEngine"),str(run),settings["codex_model"],settings["agy_model"]], check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["build", "link", "run", "paired", "resume", "configure", "close",
                                           "init-rerun", "choose-level", "register-pair"])
    parser.add_argument("lab")
    parser.add_argument("value", nargs="*")
    args = parser.parse_args()
    os.umask(0o077)
    lab = labdir(args.lab)
    if args.action == "init-rerun":
        if any(lab.iterdir()):
            parser.error("init-rerun requires a new empty lab under TMPDIR")
        prereg = REPO / "docs/evaluation/review-loop-quota-rerun-data/preregistration.md"
        shutil.copyfile(prereg, lab / "preregistration.md")
        (lab / "review-loop-rerun").touch(exist_ok=False)
    elif args.action == "register-pair":
        if not (lab/"review-loop-rerun").exists() or (lab/"paired-allocation.json").exists():
            parser.error("register-pair requires an active rerun with no prior paired allocation")
        for arm in ("B", "C"):
            for n in range(1, 4):
                result = json.loads((lab/f"{arm}-long-{n}/task.json").read_text())
                if result["state"] != "completed" or [r["verdict"] for r in result.get("reviews", [])] != ["pass"]:
                    parser.error("the stage-only calibration was conditional on six first-review passes")
        count = len((lab/"launches.jsonl").read_text().splitlines())
        if count + 4 > launch_limit(lab):
            parser.error("fewer than four launches remain")
        source = "docs/evaluation/review-loop-quota-data/runs/B-long-1-fixed.json"
        paired = json.loads((REPO/source).read_text())
        jsonfile(lab/"paired-allocation.json", dict(registered_unix=time.time(), registered_after_launch=count, limit=launch_limit(lab),
                 trigger="Six formal long B/C tasks all passed their first review.", from_reserve=4, cohort="paired",
                 runs=["B-long-1-fixed", "C-long-1-fixed"], stages=["revise-1","review-2"],
                 source=source, tree=paired["tree"], external_issue=paired["hub_reviews"][0]["issues"],
                 interpretation="Stage-only calibration. No live first review or draft. Exclude from formal means, quality gain and flow rates."))
    elif args.action == "choose-level":
        from rerun_seed import score
        if not (lab / "review-loop-rerun").exists() or any((lab / n).exists() for n in ("B-long-1", "C-long-1", "A-long-1", "seed-level-2")):
            parser.error("choose-level is for a rerun after the first two pilot deliveries")
        first = []
        for name in ("A-long-1-pilot", "A-long-2-pilot"):
            task = json.loads((lab / name / "task.json").read_text())
            if task["state"] != "completed":
                parser.error("difficulty selection requires completed pilots")
            first.append(score((lab / name / "final.md").read_text(), "long"))
        if all(q["fixed"] == q["targets"] for q in first):
            (lab / "seed-level-2").touch(exist_ok=False)
            print("2")
        else:
            print("1")
    elif args.action in ("build", "link"):
        build(lab, compile_package=args.action == "build")
    elif args.action == "configure":
        codex, agy = args.value
        directory = lab / "probes"
        login = json.loads((directory / "codex_login_status.json").read_text())
        catalog = json.loads((directory / "agy_models.json").read_text())
        offered = {line.partition("\t")[0] for line in catalog["stdout"].splitlines() if "\t" in line}
        if login["exit"] or "chatgpt" not in (login["stdout"] + login["stderr"]).lower():
            raise ValueError("official Codex probe did not confirm a ChatGPT login")
        if catalog["exit"] or agy not in offered:
            raise ValueError("requested model absent from the official subscription catalog")
        executables = {provider: shutil.which(provider) for provider in ("codex", "agy")}
        jsonfile(lab / "settings.json", dict(codex_model=codex, agy_model=agy, executables=executables))
    elif args.action == "close":
        # Only temporary credential material/references, never follow links or touch
        # the original subscription profiles.
        for relative in ("codex/.codex/auth.json", "agy/.gemini/antigravity-cli/antigravity-oauth-token",
                         "agy/Library/Preferences/com.apple.security.plist", "agy/Library/Keychains/login.keychain-db"):
            (lab/"private"/relative).unlink(missing_ok=True)
    elif args.action == "resume":
        settings = json.loads((lab / "settings.json").read_text())
        for name in args.value:
            run = lab / name
            if run.parent != lab or not (run / "task.json").is_file():
                raise ValueError("unknown run")
            subprocess.run([str(lab / "QuotaEngine"), str(run), settings["codex_model"],
                            settings["agy_model"], "--resume"], check=True)
    else:
        for name in args.value:
            start(lab, name, archived=args.action == "paired")
            if (lab / "review-loop-rerun").exists():
                result = json.loads((lab / name / "task.json").read_text())
                if result["state"] != "completed":
                    print("Stopped batch at", name, result.get("attentionReason") or result["state"])
                    sys.exit(2)
