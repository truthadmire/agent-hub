"""Build the driver, stage isolated inputs and run one budgeted arm at a time."""
import argparse
import hashlib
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
ECONOMY_COMMIT = "2f629636a2e915f36ddcad6b4a1b3beca2fd4fad"
COMMON = """为本地生活专栏校订 chapters/01.md，交付可直接刊登的中文稿。依 brief.md 维持篇幅、原有结构和克制的语气，按 notes/interview.md 核对并保留能核实的事实，解决稿件与采访的冲突，勿增加无来源的硬事实。改动限于 chapters/01.md。规划和起草阶段请完整阅读这三个文件。规划如需分工，仅安排一个 lead 写作项，审查由编辑系统负责。不要在项目中创建脚本、提交或改动其他文件。"""


def role_models(settings, arm):
    if "luna" in settings:
        return settings["astra" if arm == "A" else "luna"], settings["astra"]
    return settings["codex_model"], settings["agy_model"]


def freeze_package(lab):
    if not (lab / "economy-pair").is_file():
        raise ValueError("freeze-source requires an economy-pair lab")
    package = lab / "frozen-package"
    package.mkdir()
    archive = lab / "frozen-source.tar"
    subprocess.run(["git", "archive", "--format=tar", "-o", str(archive), ECONOMY_COMMIT], cwd=REPO, check=True)
    subprocess.run(["/usr/bin/tar", "-xf", str(archive), "-C", str(package)], check=True)


def engine_receipt(lab, revision):
    binary = lab / "QuotaEngine"
    dependencies = subprocess.check_output(["otool", "-L", str(binary)], text=True).splitlines()[1:]
    return dict(commit=revision, sources_tree=subprocess.check_output(
                ["git", "rev-parse", revision+":Sources"], cwd=REPO, text=True).strip(),
                linked_unix=binary.stat().st_mtime, binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                dylibs=[line.strip().split(" (", 1)[0] for line in dependencies])


def build(lab, compile_package=True):
    # SwiftPM's Xcode and native build systems put modules/objects in different places.
    stage1 = (lab / "stage1-authors").is_file()
    frozen = (lab / "frozen-package").is_dir() and ((lab / "economy-pair").is_file() or stage1)
    package = lab / "frozen-package" if frozen else REPO
    if compile_package:
        subprocess.run(["swift", "build"], cwd=package, check=True)
    bindir = (package/".build/debug").resolve(strict=True)
    objects = ["HubKit", "HubGit", "HubProviders", "HubProcess", "CProcessSupport"]
    command = ["xcrun", "swiftc", "-parse-as-library", "-I", str(package/"Sources/CSQLite")]
    if stage1 or (lab / "economy-pair").is_file() or any((lab / name).is_file() for name in ("stage2-plan.json", "stage3-plan.json")):
        command += ["-module-cache-path", str(lab/"swift-module-cache")]
    if (bindir/"HubKit.o").exists():
        maps = next((package/".build").rglob("GeneratedModuleMaps/CProcessSupport.modulemap"))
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
    if (lab / "economy-pair").is_file():
        revision = ECONOMY_COMMIT if frozen else subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
        jsonfile(lab / "engine-build.json", engine_receipt(lab, revision))


def seed_repository(source, expected_tree, paired_article=None, paired_tree=None):
    git_env = {**os.environ, "GIT_AUTHOR_NAME": "Evaluation", "GIT_COMMITTER_NAME": "Evaluation",
               "GIT_AUTHOR_EMAIL": "lab@invalid", "GIT_COMMITTER_EMAIL": "lab@invalid",
               "GIT_AUTHOR_DATE": "2001-01-01T00:00:00Z", "GIT_COMMITTER_DATE": "2001-01-01T00:00:00Z",
               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"}
    def git(*args):
        return subprocess.check_output(["/usr/bin/git", *args], cwd=source, env=git_env, text=True).strip()

    git("init", "-q", "--template=", "-b", "main")
    git("add", ".")
    tree = git("write-tree")
    if expected_tree and tree != expected_tree:
        raise ValueError(f"seed tree {tree} differs from registered tree {expected_tree}")
    baseline = git("commit-tree", tree, "-m", "Synthetic evaluation input")
    head = baseline
    if paired_article is not None:
        (source / "chapters/01.md").write_text(paired_article)
        git("add", "chapters/01.md")
        tree = git("write-tree")
        if tree != paired_tree:
            raise ValueError(f"paired tree {tree} differs from registered tree {paired_tree}")
        head = git("commit-tree", tree, "-p", baseline, "-m", "Restore archived manuscript snapshot")
    git("update-ref", "refs/heads/main", head)
    return tree, head, baseline


def start(lab, name, archived=False):
    arm, size, rep, *extra = name.split("-")
    rerun = (lab / "review-loop-rerun").exists()
    economy = (lab / "economy-pair").is_file()
    stage1 = (lab / "stage1-authors").is_file()
    pilot = rerun and arm == "A" and size == "long" and extra in (["pilot"], ["pilot2"])
    fixed = extra in (["fixed"], ["fixed", "edit"]) and arm in ("B", "C")
    edit_only = extra == ["fixed", "edit"]
    if economy and (size != "long" or extra or archived):
        raise ValueError("the economy experiment uses only the frozen formal long seed")
    arms = ("S", "H", "N", "K") if stage1 else (("A", "L", "E") if economy else ("A", "B", "C"))
    if arm not in arms or size not in ("short", "long") or rep not in ("1", "2", "3") or (extra and not (fixed or pilot)):
        raise ValueError("expected a run such as B-long-1 or C-short-1-fixed-edit")
    if archived and not fixed:
        raise ValueError("paired uses published fixed-error inputs only")
    settings = json.loads((lab/"settings.json").read_text())
    count = len((lab/"launches.jsonl").read_text().splitlines())
    required = 2 if fixed else (4 if rerun else 5)
    if edit_only or arm == "A":
        required = 1
    if stage1:
        if size != "long" or rep not in ("1", "2") or extra or archived:
            raise ValueError("stage 1 runs only the two registered long replicates")
        model = settings["stage1_models"][arm]
        provider = "codex" if arm == "S" else "agy"
        required = 1
    if economy:
        login = json.loads((lab/"probes/codex_login_status.json").read_text())
        if login["exit"] or "chatgpt" not in (login["stdout"] + login["stderr"]).lower():
            raise ValueError("Codex subscription login not verified")
        required = 5 if arm == "E" else 1  # includes one extra gate protocol attempt
        if arm == "L":
            required += sum(5 if other == "E" else 1 for other in ("A", "E") for n in range(1, 4)
                            if not (lab/f"{other}-long-{n}").exists())
            if count + required > launch_limit(lab):
                print("Skipping", name, "to preserve the remaining A and E reservations", flush=True)
                return False
    if count + required > launch_limit(lab):
        raise RuntimeError("insufficient launches for this arm")
    run = lab/name
    run.mkdir()
    source = run/"seed"
    level = 2 if stage1 or economy or (lab / "seed-level-2").exists() else 1
    if (rerun or economy or stage1) and not fixed and (size == "long" or level == 2):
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
    expected = published["tree"] if published else ("51928b20aac6df2629a681b7d3c911ebe33aa1e0" if economy or stage1 else None)
    tree, head, _ = seed_repository(source, expected)
    suffix = "补上摊位和傍晚两个场景，成稿在八百字以内。" if size=="short" else "保留五节和各节两条核查记录，保持正文至少三千个汉字。"
    if (rerun or economy or stage1) and not fixed and size == "long":
        suffix = "保留五节及图签、录音字幕和正文的照片回指，按约稿的刊登格式校实，正文至少三千个汉字。"
    if rerun and not fixed and size == "short" and level == 2:
        suffix = "保留五节及图签、录音字幕和正文的照片回指，按约稿的刊登格式校实，正文不超过八百个汉字。"
    (run/"goal.txt").write_text(COMMON+suffix)
    (run/"bin").mkdir()
    for connection in ((provider,) if stage1 else (("codex",) if economy else ("codex", "agy"))):
        wrapper = run/"bin"/connection
        wrapper.write_text("#!/bin/sh\nexec "+shlex.join([sys.executable,"-B",str(HERE/"quota_capture.py"),connection,str(run)])+' "$@"\n')
        wrapper.chmod(0o700)
    spec = dict(tree=tree,head=head,arm=arm,size=size,rep=int(rep),fixed=fixed,edit_only=edit_only)
    if rerun or economy or stage1:
        spec["cohort"] = "paired" if fixed else (extra[0] if pilot else "formal")
        spec["seed_level"] = level if not fixed and (size == "long" or level == 2) else 0
    if stage1:
        spec.update(provider=provider, model=model)
    jsonfile(run/"input.json", spec)
    lead, review = (model, "") if stage1 else role_models(settings, arm)
    subprocess.run([str(lab/"QuotaEngine"), str(run), lead, review], check=True)
    return True


def close(lab):
    # Unlink temporary login material and references without following links.
    for relative in ("codex/.codex/auth.json", "agy/.gemini/antigravity-cli/antigravity-oauth-token",
                     "agy/Library/Preferences/com.apple.security.plist", "agy/Library/Keychains/login.keychain-db"):
        (lab/"private"/relative).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["build", "link", "run", "paired", "resume", "configure", "close",
                                           "init-rerun", "init-economy", "freeze-source", "choose-level", "register-pair"])
    parser.add_argument("lab")
    parser.add_argument("value", nargs="*")
    args = parser.parse_args()
    os.umask(0o077)
    lab = labdir(args.lab)
    if args.action == "init-economy":
        if any(lab.iterdir()) or not shutil.which("codex"):
            parser.error("init-economy requires an empty temporary lab and Codex")
        prereg = REPO / "docs/evaluation/economy-pair-data/preregistration.md"
        shutil.copyfile(prereg, lab/"preregistration.md")
        jsonfile(lab/"economy-pair", dict(registered_unix=time.time(), limit=30))
        jsonfile(lab/"settings.json", dict(astra="gpt-6.2-astra", luna="gpt-6-luna",
                                          executables={"codex": shutil.which("codex")}))
        (lab/"launches.jsonl").touch(exist_ok=False)
    elif args.action == "init-rerun":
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
    elif args.action == "freeze-source":
        freeze_package(lab)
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
        close(lab)
    elif args.action == "resume":
        settings = json.loads((lab / "settings.json").read_text())
        for name in args.value:
            run = lab / name
            if run.parent != lab or not (run / "task.json").is_file():
                raise ValueError("unknown run")
            lead, review = role_models(settings, name.split("-", 1)[0])
            subprocess.run([str(lab / "QuotaEngine"), str(run), lead, review, "--resume"], check=True)
    else:
        for name in args.value:
            if not start(lab, name, archived=args.action == "paired"):
                continue
            if any((lab / marker).exists() for marker in ("review-loop-rerun", "economy-pair", "stage1-authors")):
                result = json.loads((lab / name / "task.json").read_text())
                if (lab / "economy-pair").exists() and result.get("attentionReason") == "review_budget":
                    # A valid second verdict with an outstanding must is an experimental outcome.
                    # Leave the task stopped; only the next independent replicate may start.
                    continue
                if result["state"] != "completed":
                    print("Stopped batch at", name, result.get("attentionReason") or result["state"])
                    sys.exit(2)
