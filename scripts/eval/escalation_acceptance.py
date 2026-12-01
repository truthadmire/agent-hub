"""Acceptance command for the escalation run: the 06:00 night boundary in docs/SPEC.md.

Agent Hub runs it inline (python3 -c) in the task worktree, so no author or reviewer can
weaken it."""
import json
import subprocess
import sys

HEADER = "employee,date,start,end,rate\n"


def report(start, end):
    data = HEADER + f"A,2026-11-23,{start},{end},12\n"
    done = subprocess.run([sys.executable, "-B", "-m", "payroll.cli", "-", "--format", "json"],
                          input=data, capture_output=True, text=True, timeout=30)
    if done.returncode != 0:
        raise SystemExit(f"payroll exited {done.returncode}: {done.stderr.strip()}")
    return json.loads(done.stdout)["rows"][0]


failures = []
row = report("06:00", "07:00")
if row["night_minutes"] != 0 or row["pay"] != "12.00":
    failures.append(f"06:00–07:00 at 12/h: expected night_minutes 0 and pay 12.00 (SPEC: night ends at 06:00), got {row}")
row = report("05:59", "06:01")
if row["night_minutes"] != 1:
    failures.append(f"05:59–06:01: expected night_minutes 1, got {row}")
for failure in failures:
    print("FAIL:", failure)
print("acceptance:", "failed" if failures else "passed")
sys.exit(1 if failures else 0)
