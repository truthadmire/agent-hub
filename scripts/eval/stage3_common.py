"""Stage 3 registration, Git tree materialization and offline scoring."""
import hashlib
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from quota_run import HERE, REPO

PLAN = HERE / "stage3-plan.json"
SEED = HERE / "code-seed"
SCORER = HERE / "code-scorer"
SOLUTION = HERE / "code-seed-solution.patch"
RATES = REPO / "docs/evaluation/stage1-authors-data/rates.json"
DEFAULT_OUTPUT = REPO / "docs/evaluation/stage3-data"
CHECK = ["python3", "-B", "-m", "unittest", "discover", "-s", "tests"]
REFERENCES = ("ISSUE.md", "docs/SPEC.md")
GIT_ENV = {**os.environ, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_TERMINAL_PROMPT": "0"}


def git(root, *args, env=GIT_ENV, binary=False):
    result = subprocess.check_output(["/usr/bin/git", *args], cwd=root, env=env)
    return result if binary else result.decode().strip()


def scorer_hashes():
    return {name: hashlib.sha256((SCORER / name).read_bytes()).hexdigest()
            for name in ("score.py", "locations.json")}


def verified_commit(repo, oid):
    if not isinstance(oid, str) or len(oid) != 40 or any(c not in "0123456789abcdef" for c in oid):
        raise ValueError("invalid snapshot commit")
    return git(repo, "rev-parse", "--verify", oid + "^{tree}")


def materialize(repo, commit, directory):
    """Export the exact registered index, independent of export-ignore rules."""
    verified_commit(repo, commit)
    directory.mkdir()
    index = directory.parent / (directory.name + ".index")
    env = {**GIT_ENV, "GIT_INDEX_FILE": str(index)}
    try:
        git(repo, "read-tree", commit, env=env)
        git(repo, "checkout-index", "--all", "--prefix=" + str(directory) + "/", env=env)
    finally:
        index.unlink(missing_ok=True)


def snapshot_score(repo, commit):
    with tempfile.TemporaryDirectory(prefix="stage3-score.", dir=repo.parent) as directory:
        root = Path(directory) / "tree"
        materialize(repo, commit, root)
        return score_tree(root)


def score_tree(root, calibration=False):
    import json

    command = [sys.executable, "-I", "-B", str(SCORER / "score.py"), str(root), "--seed", str(SEED)]
    if calibration:
        command.append("--calibration")
    result = subprocess.run(command, capture_output=True, timeout=80, text=True, check=True)
    return json.loads(result.stdout)


def command_state(task, commit):
    checks = [check for check in task.get("verifications", []) if check.get("snapshot") == commit
              and check.get("command") == CHECK and not check["name"].startswith("Baseline · ")]
    return checks[-1]["state"] if checks else None
