"""SQLite persistence. The schema version is kept in the `schema_version` table."""
import sqlite3
from datetime import datetime

from .models import Booking, Event

SCHEMA_VERSION = 1

SCHEMA = [
    """CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)""",
    """CREATE TABLE IF NOT EXISTS events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        starts_at TEXT NOT NULL,
        capacity INTEGER NOT NULL CHECK (capacity > 0),
        price_cents INTEGER NOT NULL CHECK (price_cents >= 0)
    )""",
    """CREATE TABLE IF NOT EXISTS bookings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_id INTEGER NOT NULL REFERENCES events(id),
        customer TEXT NOT NULL,
        seats INTEGER NOT NULL CHECK (seats > 0),
        status TEXT NOT NULL,
        total_cents INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        refund_cents INTEGER
    )""",
]


class Store:
    def __init__(self, path=":memory:"):
        self.db = sqlite3.connect(path, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA foreign_keys = ON")
        self._migrate()

    def _migrate(self):
        for statement in SCHEMA:
            self.db.execute(statement)
        row = self.db.execute("SELECT version FROM schema_version").fetchone()
        if row is None:
            self.db.execute("INSERT INTO schema_version (version) VALUES (?)", (SCHEMA_VERSION,))

    def schema_version(self):
        return self.db.execute("SELECT version FROM schema_version").fetchone()["version"]

    def transaction(self):
        return _Transaction(self.db)

    # Events

    def add_event(self, name, starts_at, capacity, price_cents):
        cur = self.db.execute("INSERT INTO events (name, starts_at, capacity, price_cents) VALUES (?, ?, ?, ?)",
                              (name, starts_at.isoformat(), capacity, price_cents))
        return self.event(cur.lastrowid)

    def event(self, event_id):
        row = self.db.execute("SELECT * FROM events WHERE id = ?", (event_id,)).fetchone()
        return _event(row) if row else None

    def events(self):
        return [_event(r) for r in self.db.execute("SELECT * FROM events ORDER BY starts_at, id")]

    # Bookings

    def add_booking(self, event_id, customer, seats, status, total_cents, created_at):
        cur = self.db.execute(
            "INSERT INTO bookings (event_id, customer, seats, status, total_cents, created_at) VALUES (?, ?, ?, ?, ?, ?)",
            (event_id, customer, seats, status, total_cents, created_at.isoformat()))
        return self.booking(cur.lastrowid)

    def booking(self, booking_id):
        row = self.db.execute("SELECT * FROM bookings WHERE id = ?", (booking_id,)).fetchone()
        return _booking(row) if row else None

    def bookings(self, event_id, status=None):
        sql, args = "SELECT * FROM bookings WHERE event_id = ?", [event_id]
        if status is not None:
            sql += " AND status = ?"
            args.append(status)
        return [_booking(r) for r in self.db.execute(sql + " ORDER BY id", args)]

    def seats_taken(self, event_id):
        row = self.db.execute("SELECT COALESCE(SUM(seats), 0) AS n FROM bookings WHERE event_id = ? AND status != 'cancelled'",
                              (event_id,)).fetchone()
        return row["n"]

    def set_status(self, booking_id, status, refund_cents=None):
        self.db.execute("UPDATE bookings SET status = ?, refund_cents = ? WHERE id = ?", (status, refund_cents, booking_id))


class _Transaction:
    def __init__(self, db):
        self.db = db

    def __enter__(self):
        self.db.execute("BEGIN IMMEDIATE")
        return self

    def __exit__(self, kind, value, traceback):
        self.db.execute("ROLLBACK" if kind else "COMMIT")
        return False


def _event(row):
    return Event(id=row["id"], name=row["name"], starts_at=datetime.fromisoformat(row["starts_at"]),
                 capacity=row["capacity"], price_cents=row["price_cents"])


def _booking(row):
    return Booking(id=row["id"], event_id=row["event_id"], customer=row["customer"], seats=row["seats"],
                   status=row["status"], total_cents=row["total_cents"],
                   created_at=datetime.fromisoformat(row["created_at"]), refund_cents=row["refund_cents"])
