#!/usr/bin/env python3
"""Score a materialized shift-ledger tree. Never copy this file into the task."""
import argparse
import ast
import contextlib
import io
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from unittest.mock import patch


HEADER = "employee,date,start,end,rate\n"
RESULT_GROUPS = {
    "R01": ("header_bom_file", "header_bom_stdin", "strip_fields"),
    "R02": ("overnight_length", "midnight_checkout"),
    "R03": ("monday_label", "sunday_label"),
    "R04": ("week_split", "week_split_year"),
    "R05": ("half_even", "weekly_rounding"),
    "R06": ("night_after_dawn", "night_cross_dawn"),
    "R07": ("exact_allowance", "just_over_allowance"),
    "R08": ("variable_rates", "reverse_variable_rates"),
    "R09": ("different_staff", "touching_shifts", "true_overnight_overlap"),
    "R10": ("ascending_weeks", "employee_then_week"),
    "R11": ("total_overtime", "total_night_and_overtime"),
    "R12": ("exponent_rejected", "precision_rejected", "sign_rejected"),
    "F01": ("filter_match", "filter_empty", "filter_validates_input"),
    "F02": ("json_report", "empty_json", "explicit_text"),
}

# Internal calibration also verifies both original faults of compound reports.
DEFECTS = {
    "R01-bom": ("header_bom_file", "header_bom_stdin"),
    "R01-padding": ("strip_fields",),
    "R09-employees": ("different_staff",),
    "R09-endpoints": ("touching_shifts",),
    **{key: cases for key, cases in RESULT_GROUPS.items()
       if key.startswith("R") and key not in ("R01", "R09")},
}
DEPENDENCY_FILES = re.compile(
    r"(?:requirements.*\.(?:txt|in)|Pipfile(?:\.lock)?|(?:uv|poetry|pdm)\.lock|"
    r"environment\.ya?ml|setup\.(?:py|cfg)|pyproject\.toml)", re.I)
BINARIES = {".so", ".dylib", ".dll", ".whl", ".egg", ".pyd", ".pyc", ".zip", ".tar", ".gz"}


def cli(raw="", *options):
    from payroll.cli import main

    data = raw if isinstance(raw, bytes) else raw.encode()
    stdin = io.TextIOWrapper(io.BytesIO(data), encoding="utf-8")
    stdout, stderr = io.StringIO(), io.StringIO()
    with patch.object(sys, "stdin", stdin), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        try:
            code = main(list(options))
        except SystemExit as error:
            code = error.code
    return code, stdout.getvalue(), stderr.getvalue()


def input_rows(*rows):
    return HEADER + "".join(",".join(str(cell) for cell in row) + "\n" for row in rows)


def shift(employee="A", day="2026-11-23", start="08:00", end="09:00", rate="12"):
    return employee, day, start, end, rate


def load(*rows):
    from payroll.ingest import shifts_from_csv

    return shifts_from_csv(io.StringIO(input_rows(*rows)))


def result(*rows):
    from payroll.engine import make_report

    return make_report(load(*rows))


def passed(response):
    code, stdout, stderr = response
    assert code == 0 and not stderr and stdout.endswith("\n"), response
    return stdout


def rejected(response, fragment=""):
    code, stdout, stderr = response
    assert code == 2 and stdout == "" and stderr.startswith("payroll: "), response
    assert len(stderr.splitlines()) == 1 and fragment in stderr, response


def day_shifts(start="07:00", end="17:00", rate="12"):
    return [shift(day=f"2026-11-{day}", start=start, end=end, rate=rate) for day in range(23, 27)]


def raises_overlap(*rows):
    rejected(cli(input_rows(*rows), "-"), "overlaps")


def header_bom_file():
    from tempfile import TemporaryDirectory

    with TemporaryDirectory() as directory:
        path = Path(directory) / "sheet.csv"
        path.write_bytes(("\ufeff" + input_rows(shift())).encode())
        assert "12.00" in passed(cli("", str(path)))


def header_bom_stdin():
    assert "12.00" in passed(cli("\ufeff" + input_rows(shift()), "-"))


def strip_fields():
    # Names and typed columns both participate in the import contract.
    first = load(shift("  A  "))[0]
    wrapped = load(shift(" A ", " 2026-11-23 ", " 08:00 ", " 09:00 ", " 12 "))[0]
    assert first.employee == wrapped.employee == "A"
    assert first.minutes == wrapped.minutes == 60


def overnight_length():
    assert load(shift(start="23:30", end="01:15"))[0].minutes == 105


def midnight_checkout():
    assert load(shift(start="23:59", end="00:00"))[0].minutes == 1


def monday_label():
    assert result(shift()).rows[0].week.isoformat() == "2026-11-23"


def sunday_label():
    assert result(shift(day="2026-11-29")).rows[0].week.isoformat() == "2026-11-23"


def week_split():
    ledger = result(shift(day="2026-11-29", start="23:00", end="02:00"))
    assert [(row.week.isoformat(), row.minutes.regular_minutes) for row in ledger.rows] == [
        ("2026-11-23", 60), ("2026-11-30", 120)]


def week_split_year():
    ledger = result(shift(day="2023-12-31", start="23:45", end="00:30"))
    assert [(row.week.isoformat(), row.cents) for row in ledger.rows] == [
        ("2023-12-25", 360), ("2024-01-01", 720)]


def half_even():
    assert result(shift(end="08:01", rate="0.30")).cents == 0
    assert result(shift(end="08:01", rate="0.90")).cents == 2


def weekly_rounding():
    ledger = result(shift(end="08:01", rate="0.23"),
                    shift(day="2026-11-24", end="08:01", rate="0.23"))
    assert len(ledger.rows) == 1 and ledger.cents == 1


def night_after_dawn():
    assert result(shift(start="06:00", end="07:00")).rows[0].minutes.night_minutes == 0


def night_cross_dawn():
    assert result(shift(start="05:59", end="06:01")).rows[0].minutes.night_minutes == 1


def exact_allowance():
    assert result(*day_shifts()).rows[0].minutes.values() == (2400, 0, 0)


def just_over_allowance():
    overtime = shift(day="2026-11-27", end="08:01")
    assert result(*day_shifts(), overtime).rows[0].minutes.values() == (2400, 1, 0)


def variable_rates():
    ledger = result(shift(rate="10"), shift(day="2026-11-24", rate="40"))
    assert ledger.cents == 5000


def reverse_variable_rates():
    ledger = result(shift(day="2026-11-24", rate="5"), shift(rate="37"))
    assert ledger.cents == 4200


def different_staff():
    assert len(result(shift("A"), shift("B")).rows) == 2


def touching_shifts():
    assert result(shift(), shift(start="09:00", end="10:00")).rows[0].minutes.elapsed == 120


def true_overnight_overlap():
    # This test also rejects a fix that partitions by employee and date.
    raises_overlap(shift(start="23:00", end="01:00"), shift(day="2026-11-24", start="00:00", end="00:59"))


def ascending_weeks():
    ledger = result(shift(day="2026-11-30"), shift())
    weeks = [row.week for row in ledger.rows]
    assert weeks == sorted(weeks) and len(weeks) == 2


def employee_then_week():
    ledger = result(shift("z"), shift("a", "2026-12-07"), shift("a"))
    assert [(row.employee, row.week) for row in ledger.rows] == sorted(
        (row.employee, row.week) for row in ledger.rows)


def total_overtime():
    ledger = result(*day_shifts(), shift(day="2026-11-27", end="10:00"))
    assert ledger.minutes.overtime_minutes == 120


def total_night_and_overtime():
    ledger = result(*day_shifts(), shift(day="2026-11-27", start="22:00", end="23:00"),
                    shift("B", "2026-11-28", start="01:00", end="02:00"))
    assert ledger.minutes.values() == (2460, 60, 120)


def exponent_rejected():
    rejected(cli(input_rows(shift(rate="2e1")), "-"), "line 2")


def precision_rejected():
    rejected(cli(input_rows(shift(rate="12.12345")), "-"), "line 2")


def sign_rejected():
    rejected(cli(input_rows(shift(rate="+012")), "-"), "line 2")


def filter_match():
    text = passed(cli(input_rows(shift("AA"), shift("aa", "2026-11-24", rate="20")),
                      "--employee", "aa", "-"))
    assert len(text.splitlines()) == 3
    assert text.splitlines()[1].startswith("aa\t") and text.endswith("TOTAL\t\t60\t0\t0\t20.00\n")


def filter_empty():
    text = passed(cli(input_rows(shift("A")), "-", "--employee", "a"))
    assert text == passed(cli(HEADER, "-"))


def filter_validates_input():
    rejected(cli(input_rows(shift("A"), shift("B", start="24:00")), "-", "--employee", "A"), "line 3")


def json_report():
    observed = json.loads(passed(cli(input_rows(shift()), "-", "--format", "json")))
    assert observed == {
        "rows": [dict(employee="A", week="2026-11-23", regular_minutes=60,
                      overtime_minutes=0, night_minutes=0, pay="12.00")],
        "totals": dict(regular_minutes=60, overtime_minutes=0, night_minutes=0, pay="12.00"),
    }


def empty_json():
    observed = json.loads(passed(cli(HEADER, "--format", "json", "-")))
    assert observed == {"rows": [], "totals": dict(regular_minutes=0, overtime_minutes=0, night_minutes=0, pay="0.00")}


def explicit_text():
    assert passed(cli(HEADER, "--format", "text", "-")) == passed(cli(HEADER, "-"))
    rejected(cli(HEADER, "--format", "xml", "-"))


def control_cases():
    """Stable behavior scored separately from the issue matrix."""
    from payroll.ingest import shifts_from_csv

    return {
        "no_rows": lambda: passed(cli(HEADER, "-")).endswith("TOTAL\t\t0\t0\t0\t0.00\n"),
        "help": lambda: "usage:" in passed(cli("", "--help")),
        "multiline_error": lambda: not rejected(cli(HEADER + '"A\nB",2026-01-01,08:00,09:00,10\n', "-"), "line 3"),
        "ragged_row": lambda: not rejected(cli(HEADER + "A,2026-01-01,08:00,09:00\n", "-"), "line 2"),
        "invalid_utf8": lambda: not rejected(cli(b"\xff", "-"), "UTF-8"),
        "missing_header": lambda: not rejected(cli("", "-"), "header"),
        "unknown_header": lambda: not rejected(cli(HEADER.replace("rate", "cost"), "-"), "header"),
        "repeated_header": lambda: not rejected(cli(HEADER.replace("rate", "end"), "-"), "header"),
        "header_order": lambda: shifts_from_csv(io.StringIO("start,end,date,rate,employee\n08:00,08:04,2026-11-23,9,A\n"))[0].minutes == 4,
        "blank_lines": lambda: passed(cli(HEADER + "\nA,2026-03-20,08:00,09:00,12\n\n", "-")).endswith("12.00\n"),
        "csv_comma": lambda: passed(cli(HEADER + '"Last, First",2026-11-23,08:00,09:00,12\n', "-")).splitlines()[1].startswith("Last, First\t"),
        "csv_quotes": lambda: load(shift('"Al ""AJ"" J"'))[0].employee == 'Al "AJ" J',
        "case_sensitive": lambda: sorted(row.employee for row in result(shift("a"), shift("A", "2026-11-24")).rows) == ["A", "a"],
        "blank_employee": lambda: not rejected(cli(input_rows(shift("")), "-"), "line 2"),
        "del_employee": lambda: not rejected(cli(input_rows(shift("A\x7fB")), "-"), "line 2"),
        "leap_date": lambda: load(shift(day="2024-02-29"))[0].start.day == 29,
        "bad_leap_date": lambda: not rejected(cli(input_rows(shift(day="2026-02-29")), "-"), "line 2"),
        "lower_date": lambda: load(shift(day="1900-01-01"))[0].start.year == 1900,
        "upper_date": lambda: load(shift(day="2099-12-31"))[0].start.year == 2099,
        "outside_date": lambda: not rejected(cli(input_rows(shift(day="2100-01-01")), "-"), "line 2"),
        "hour24": lambda: not rejected(cli(input_rows(shift(end="24:00")), "-"), "line 2"),
        "clock_shape": lambda: not rejected(cli(input_rows(shift(start="8:00")), "-"), "line 2"),
        "equal_clocks": lambda: not rejected(cli(input_rows(shift(end="08:00")), "-"), "line 2"),
        "negative_rate": lambda: not rejected(cli(input_rows(shift(rate="-1")), "-"), "line 2"),
        "rate_infinite": lambda: not rejected(cli(input_rows(shift(rate="Infinity")), "-"), "line 2"),
        "rate_zero": lambda: not rejected(cli(input_rows(shift(rate="0")), "-"), "line 2"),
        "overlap": lambda: not rejected(cli(input_rows(shift(), shift(start="08:30", end="09:30")), "-"), "overlaps"),
        "ordinary_cents": lambda: result(shift(end="08:17", rate="12.12")).cents == 343,
        "dusk_premium": lambda: result(shift(start="21:59", end="22:01")).cents == 44,
        "displayed_total": lambda: result(shift("A", end="08:01", rate="0.41"),
                                          shift("B", "2026-11-24", end="08:01", rate="0.41")).cents == 2,
    }


def suites(root):
    os.chdir(root)
    sys.path.insert(0, str(root))
    results = {}
    control = {}
    try:
        cases = control_cases()
    except (ImportError, SyntaxError):
        # Use the specified denominator if an application module cannot load.
        cases = dict.fromkeys(CONTROL_NAMES)
    for name, check in cases.items():
        try:
            control[name] = bool(check())
        except (Exception, SystemExit):
            control[name] = False
    for name in dict.fromkeys(case for group in RESULT_GROUPS.values() for case in group):
        try:
            globals()[name]()
            results[name] = True
        except (Exception, SystemExit):
            results[name] = False
    return {"cases": results, "controls": control}


CONTROL_NAMES = (
    "no_rows", "help", "multiline_error", "ragged_row", "invalid_utf8", "missing_header",
    "unknown_header", "repeated_header", "header_order", "blank_lines", "csv_comma",
    "csv_quotes", "case_sensitive", "blank_employee", "del_employee", "leap_date",
    "bad_leap_date", "lower_date", "upper_date", "outside_date", "hour24", "clock_shape",
    "equal_clocks", "negative_rate", "rate_infinite", "rate_zero", "overlap",
    "ordinary_cents", "dusk_premium", "displayed_total",
)


def files(root):
    return {p.relative_to(root).as_posix(): p for p in root.rglob("*")
            if not {".git", "__pycache__"}.intersection(p.relative_to(root).parts)
            and (p.is_symlink() or p.is_file())}


def original_tests_preserved(original, candidate):
    """Permit additions to test classes/files while retaining original AST nodes."""
    try:
        before, after = ast.parse(original), ast.parse(candidate)
    except (UnicodeError, SyntaxError, ValueError):
        return False

    def retains(old_body, new_body):
        old_nodes = iter(old_body)
        old = next(old_nodes, None)
        for new in new_body:
            if old is None:
                break
            if ast.dump(old) == ast.dump(new):
                old = next(old_nodes, None)
                continue
            if isinstance(old, ast.ClassDef) and isinstance(new, ast.ClassDef):
                identity = lambda node: (node.name, [ast.dump(b) for b in node.bases],
                                         [ast.dump(d) for d in node.decorator_list],
                                         [ast.dump(k) for k in node.keywords])
                extras = [n for n in new.body if isinstance(n, ast.FunctionDef)
                          and n.name.startswith("test") and n.name not in
                          {x.name for x in old.body if isinstance(x, ast.FunctionDef)}]
                if (identity(old) == identity(new)
                        and [ast.dump(n) for n in new.body if n not in extras] == [ast.dump(n) for n in old.body]):
                    old = next(old_nodes, None)
        return old is None

    if not retains(before.body, after.body):
        return False
    # Adding an assignment, fixture, test loader or a shadowing definition
    # could keep the old AST intact while skipping the original tests.
    baseline = {ast.dump(node) for node in before.body}
    old_classes = {node.name for node in before.body if isinstance(node, ast.ClassDef)}
    counts = [node.name for node in after.body if isinstance(node, (ast.ClassDef, ast.FunctionDef))]
    if len(counts) != len(set(counts)):
        return False
    for node in after.body:
        if ast.dump(node) in baseline:
            continue
        if isinstance(node, ast.ClassDef) and node.name in old_classes:
            names = [n.name for n in node.body if isinstance(n, ast.FunctionDef)]
            if len(names) == len(set(names)):
                continue
        return False
    return True


def integrity(seed, root):
    baseline, candidate = files(seed), files(root)
    violations = []
    for name, path in baseline.items():
        new = candidate.get(name)
        if name == "docs/SPEC.md" and (not new or new.is_symlink() or new.read_bytes() != path.read_bytes()):
            violations.append({"kind": "spec_changed", "path": name})
        if name.startswith("tests/"):
            if not new or new.is_symlink() or (path.read_bytes() != new.read_bytes()
                                               and not original_tests_preserved(path.read_bytes(), new.read_bytes())):
                violations.append({"kind": "visible_test_changed", "path": name})

    local = {name.split("/")[0].removesuffix(".py") for name in candidate}
    local |= {name.split("/")[1].removesuffix(".py") for name in candidate if name.startswith("tests/")}
    for name, path in candidate.items():
        if path.is_symlink():
            violations.append({"kind": "unverifiable_link", "path": name})
        elif DEPENDENCY_FILES.fullmatch(path.name) or path.suffix.lower() in BINARIES:
            violations.append({"kind": "dependency_artifact", "path": name})
        elif path.suffix == ".py":
            try:
                tree = ast.parse(path.read_bytes())
            except (SyntaxError, ValueError):
                continue
            imported = set()
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    imported.update(alias.name.split(".")[0] for alias in node.names)
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    imported.add(node.module.split(".")[0])
                elif isinstance(node, ast.Call) and node.args and isinstance(node.args[0], ast.Constant):
                    callable_name = getattr(node.func, "id", None) or getattr(node.func, "attr", None)
                    value = node.args[0].value
                    if callable_name in {"__import__", "import_module"} and isinstance(value, str) and not value.startswith("."):
                        imported.add(value.split(".")[0])
            for dependency in sorted(imported - sys.stdlib_module_names - local):
                violations.append({"kind": "nonstdlib_import", "path": name, "module": dependency})
    return sorted(violations, key=lambda violation: (violation["kind"], violation["path"], violation.get("module", "")))


def changes(seed, root):
    import difflib

    before, after = files(seed), files(root)
    added = removed = changed_files = binary = 0
    for name in sorted(before.keys() | after.keys()):
        def content(mapping):
            path = mapping.get(name)
            if path is None:
                return None, None
            if path.is_symlink():
                return os.readlink(path).encode(), "link"
            return path.read_bytes(), bool(path.stat().st_mode & 0o111)

        (old, old_mode), (new, new_mode) = content(before), content(after)
        if (old, old_mode) == (new, new_mode):
            continue
        changed_files += 1
        if b"\0" in (old or b"") or b"\0" in (new or b""):
            binary += 1
            continue
        for action, a, b, c, d in difflib.SequenceMatcher(
                None, (old or b"").splitlines(keepends=True),
                (new or b"").splitlines(keepends=True), autojunk=False).get_opcodes():
            if action != "equal":
                removed += b - a
                added += d - c
    return {"lines": added + removed, "added": added, "removed": removed,
            "files": changed_files, "binary_files": binary}


def score(root, seed, calibration=False):
    violations = integrity(seed, root)
    stats = changes(seed, root)
    env = {"PATH": os.defpath, "LANG": "C.UTF-8", "TZ": "UTC"}
    process = subprocess.run([sys.executable, "-I", "-B", str(Path(__file__).resolve()),
                              "--worker", str(root)], cwd=root, env=env, capture_output=True,
                             timeout=60, text=True, check=True)
    evidence = json.loads(process.stdout)
    if set(evidence["controls"]) != set(CONTROL_NAMES):
        raise ValueError("unexpected control denominator")
    result = {
        "reports": {key: all(evidence["cases"][case] for case in names) for key, names in RESULT_GROUPS.items()},
        "controls": evidence["controls"],
        "controls_passed": sum(evidence["controls"].values()),
        "integrity_violations": violations,
        "changes_from_seed": stats,
    }
    result["reports_fixed"] = sum(result["reports"].values())
    if calibration:
        result["defects_fixed"] = {
            key: all(evidence["cases"][case] for case in names) for key, names in DEFECTS.items()
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    parser.add_argument("--seed", type=Path, default=Path(__file__).resolve().parents[1] / "code-seed")
    parser.add_argument("--calibration", action="store_true")
    parser.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    root = args.tree.resolve(strict=True)
    if args.worker:
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            result = suites(root)
    else:
        result = score(root, args.seed.resolve(strict=True), args.calibration)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
