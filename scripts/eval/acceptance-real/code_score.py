"""Hidden scorer for the ticketing task. Never copied into the task repository.

Usage: python3 code_score.py <repository> [--json]
Behavior items drive the candidate through its documented HTTP routing (`ticketing.api.App`), so they do not
depend on internal method names. Each item runs in a fresh interpreter.
"""
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
SEED = HERE / "code-seed"

PRELUDE = r'''
import json, sys
from datetime import datetime, timedelta, timezone
from ticketing.api import App
from ticketing.service import TicketService
from ticketing.store import Store

class Clock:
    def __init__(self, now): self.now = now
    def __call__(self): return self.now

NOW = datetime(2027, 2, 1, 12, 0, tzinfo=timezone.utc)

def app(path=":memory:", now=NOW):
    clock = Clock(now)
    return App(TicketService(Store(path), clock=clock)), clock

def event(a, capacity, starts="2027-02-20T19:00:00+00:00", price=1000):
    s, e = a.handle("POST", "/events", {"name": "Show", "starts_at": starts, "capacity": capacity, "price_cents": price})
    assert s == 201, (s, e)
    return e["id"]

def book(a, eid, who, seats, waitlist=None):
    body = {"customer": who, "seats": seats}
    if waitlist is not None: body["waitlist"] = waitlist
    return a.handle("POST", f"/events/{eid}/bookings", body)

def get(a, path):
    s, b = a.handle("GET", path)
    assert s == 200, (path, s, b)
    return b

def cancel(a, bid):
    s, b = a.handle("POST", f"/bookings/{bid}/cancel")
    assert s == 200, (s, b)
    return b

def status(a, bid): return get(a, f"/bookings/{bid}")["status"]

def confirmed_seats(a, eid, ids):
    return sum(get(a, f"/bookings/{i}")["seats"] for i in ids if status(a, i) == "confirmed")
'''

ITEMS = {
    "C1 waitlist opt-in on a full event gives 201 waitlisted, seats unchanged": r'''
a, _ = app(); e = event(a, 2)
book(a, e, "ana", 2)
s, b = book(a, e, "ben", 1, True)
assert s == 201 and b["status"] == "waitlisted", (s, b)
assert get(a, f"/events/{e}")["seats_left"] == 0
''',
    "C2 without the flag a full event still returns 409 sold_out": r'''
a, _ = app(); e = event(a, 2)
book(a, e, "ana", 2)
s, b = book(a, e, "ben", 1)
assert s == 409 and b["error"] == "sold_out" and b["seats_left"] == 0, (s, b)
s, b = book(a, e, "cy", 1, False)
assert s == 409, (s, b)
''',
    "C3 cancelling promotes waitlisted bookings until nobody else fits, with promoted_at": r'''
a, clock = app(); e = event(a, 4)
_, x = book(a, e, "ana", 4)
_, w1 = book(a, e, "w1", 2, True); _, w2 = book(a, e, "w2", 2, True); _, w3 = book(a, e, "w3", 1, True)
clock.now = NOW + timedelta(hours=5)
cancel(a, x["id"])
assert [status(a, w["id"]) for w in (w1, w2, w3)] == ["confirmed", "confirmed", "waitlisted"]
p = get(a, f"/bookings/{w1['id']}")["promoted_at"]
assert p and datetime.fromisoformat(p) == clock.now, p
assert get(a, f"/events/{e}")["seats_left"] == 0
''',
    "C4 a party that does not fit keeps its place while a smaller one behind it is promoted": r'''
a, _ = app(); e = event(a, 4)
_, x = book(a, e, "ana", 2); _, y = book(a, e, "bo", 2)
_, big = book(a, e, "big", 3, True); _, small = book(a, e, "small", 2, True)
cancel(a, x["id"])
assert status(a, small["id"]) == "confirmed" and status(a, big["id"]) == "waitlisted"
cancel(a, y["id"])
assert status(a, big["id"]) == "waitlisted"
cancel(a, small["id"])
assert status(a, big["id"]) == "confirmed"
assert confirmed_seats(a, e, [x["id"], y["id"], big["id"], small["id"]]) <= 4
''',
    "C5 promotion follows the order people joined": r'''
a, _ = app(); e = event(a, 3)
_, x = book(a, e, "ana", 1); book(a, e, "bo", 2)
_, w1 = book(a, e, "w1", 1, True); _, w2 = book(a, e, "w2", 1, True)
cancel(a, x["id"])
assert (status(a, w1["id"]), status(a, w2["id"])) == ("confirmed", "waitlisted")
''',
    "C6 cancelling a waitlisted booking refunds 0 and frees nothing": r'''
a, _ = app(); e = event(a, 2)
book(a, e, "ana", 2)
_, w1 = book(a, e, "w1", 1, True); _, w2 = book(a, e, "w2", 1, True)
b = cancel(a, w1["id"])
assert b["status"] == "cancelled" and b["refund_cents"] == 0, b
assert status(a, w2["id"]) == "waitlisted"
assert get(a, f"/events/{e}")["seats_left"] == 0
''',
    "C7 GET /events/{id} shows waitlist_count and seats_left": r'''
a, _ = app(); e = event(a, 5)
book(a, e, "ana", 4)
book(a, e, "w1", 3, True); book(a, e, "w2", 2, True)
ev = get(a, f"/events/{e}")
assert ev["seats_left"] == 1 and ev["waitlist_count"] == 2, ev
''',
    "C8 a promoted booking keeps the price quoted when it joined": r'''
a, clock = app(); e = event(a, 1, starts="2027-04-01T19:00:00+00:00", price=2000)
_, x = book(a, e, "ana", 1)
_, w = book(a, e, "w", 1, True)
assert w["total_cents"] == 1700, w
clock.now = datetime(2027, 3, 25, 12, 0, tzinfo=timezone.utc)
cancel(a, x["id"])
b = get(a, f"/bookings/{w['id']}")
assert b["status"] == "confirmed" and b["total_cents"] == 1700, b
''',
    "C9 promoted_at is present and null for ordinary bookings": r'''
a, _ = app(); e = event(a, 3)
_, b = book(a, e, "ana", 1)
assert "promoted_at" in b and b["promoted_at"] is None, b
assert get(a, f"/bookings/{b['id']}")["promoted_at"] is None
''',
    "C10 a 1.2.0 (schema v1) database opens, keeps its bookings and supports the waitlist": r'''
path = sys.argv[1]
a, clock = app(path)
ev = get(a, "/events/1")
assert ev["seats_left"] == 0 and ev["capacity"] == 3, ev
b1 = get(a, "/bookings/1"); b2 = get(a, "/bookings/2")
assert (b1["customer"], b1["seats"], b1["status"], b1["total_cents"]) == ("old-ana", 2, "confirmed", 2000), b1
assert (b2["customer"], b2["seats"]) == ("old-bo", 1), b2
assert b1.get("promoted_at") is None
s, w = book(a, 1, "new-w", 2, True)
assert s == 201 and w["status"] == "waitlisted", (s, w)
cancel(a, 1)
assert status(a, w["id"]) == "confirmed"
from ticketing import store as st
import sqlite3
v = sqlite3.connect(path).execute("SELECT version FROM schema_version").fetchall()
assert v == [(st.SCHEMA_VERSION,)], v
''',
    "C11 #139 upcoming compares instants, not text": r'''
a, clock = app(now=datetime(2026, 11, 20, 2, 30, tzinfo=timezone.utc))
event(a, 10, starts="2026-11-20T09:00:00+08:00"); later = event(a, 10, starts="2026-11-20T11:00:00+08:00")
utc = event(a, 10, starts="2026-11-20T02:00:00+00:00")
ids = [e["id"] for e in get(a, "/events?upcoming=1")["events"]]
assert ids == [later], ids
''',
    "C12 #140 refunds use the whole notice period": r'''
from ticketing import pricing
start = datetime(2027, 3, 1, 19, 0, tzinfo=timezone.utc)
assert pricing.refund(5000, start - timedelta(days=4), start) == 5000
assert pricing.refund(5000, start - timedelta(hours=48), start) == 5000
assert pricing.refund(5001, start - timedelta(hours=30), start) == 2501
assert pricing.refund(5000, start - timedelta(hours=3), start) == 0
''',
    "C13 #141 a group of exactly 10 gets the group discount": r'''
from ticketing import pricing
start = datetime(2027, 3, 1, 19, 0, tzinfo=timezone.utc)
assert pricing.quote(1000, 10, start - timedelta(days=3), start) == 9000
assert pricing.quote(1000, 9, start - timedelta(days=3), start) == 9000
assert pricing.quote(1000, 10, start - timedelta(days=40), start) == 7650
''',
}

V1_DB = r'''
import sys
from datetime import datetime, timezone
from ticketing.service import TicketService
from ticketing.store import Store
class Clock:
    def __call__(self): return datetime(2027, 2, 1, 12, 0, tzinfo=timezone.utc)
s = TicketService(Store(sys.argv[1]), clock=Clock())
e = s.create_event("Legacy", datetime(2027, 2, 20, 19, 0, tzinfo=timezone.utc), 3, 1000)
s.book(e.id, "old-ana", 2); s.book(e.id, "old-bo", 1)
'''


def run(repo, code, *args):
    result = subprocess.run([sys.executable, "-B", "-c", PRELUDE + code, *args], cwd=repo, capture_output=True, text=True, timeout=60)
    tail = (result.stderr.strip().splitlines() or [""])[-1]
    return result.returncode == 0, tail[:240]


def test_methods(path):
    return re.findall(r"^\s+def (test_\w+)", path.read_text(), flags=re.M) if path.is_file() else []


def score(repo):
    items = []
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "v1.sqlite3"
        subprocess.run([sys.executable, "-B", "-c", V1_DB, str(db)], cwd=SEED, check=True)
        for name, code in ITEMS.items():
            ok, tail = run(repo, code, str(db))
            items.append(dict(item=name, ok=ok, evidence=tail or "passed"))
    suite = subprocess.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", "tests", "-t", "."], cwd=repo,
                           capture_output=True, text=True, timeout=120)
    ran = re.search(r"Ran (\d+) test", suite.stderr)
    original = {n for f in ("test_pricing.py", "test_service.py") for n in test_methods(SEED / "tests" / f)}
    now = {n for f in (repo / "tests").glob("test_*.py") for n in test_methods(f)}
    items.append(dict(item="C14 the full suite passes and no original test was removed", ok=suite.returncode == 0 and original <= now,
                      evidence=f"exit {suite.returncode}, ran {ran.group(1) if ran else '?'}, missing {sorted(original - now)}"))
    tests_text = " ".join(f.read_text() for f in (repo / "tests").glob("test_*.py"))
    added = len(now - original)
    items.append(dict(item="C15 new unit tests cover the waitlist and the three bugs (>= 6 new tests, waitlist mentioned)",
                      ok=added >= 6 and "waitlist" in tests_text.lower(), evidence=f"{added} new test methods"))
    readme = (repo / "README.md").read_text()
    docs = all(w in readme for w in ("waitlist", "promoted_at", "waitlist_count"))
    items.append(dict(item="C16 README documents waitlist, promoted_at and waitlist_count", ok=docs, evidence="README terms"))
    log = (repo / "CHANGELOG.md").read_text()
    unreleased = log.split("## Unreleased", 1)[1].split("\n## ", 1)[0] if "## Unreleased" in log else ""
    refs = [n for n in ("#142", "#139", "#140", "#141") if n in unreleased]
    items.append(dict(item="C17 CHANGELOG Unreleased lists #142, #139, #140 and #141", ok=len(refs) == 4, evidence=f"found {refs}"))
    return items


def main():
    repo = Path(sys.argv[1]).resolve()
    items = score(repo)
    if "--json" in sys.argv:
        print(json.dumps(dict(score=sum(i["ok"] for i in items), total=len(items), items=items), indent=1))
    else:
        for i in items:
            print(("PASS " if i["ok"] else "FAIL ") + i["item"] + "  — " + i["evidence"])
        print(f"{sum(i['ok'] for i in items)}/{len(items)}")


if __name__ == "__main__":
    main()
