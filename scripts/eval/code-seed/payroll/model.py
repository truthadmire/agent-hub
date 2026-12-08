"""Timing and money types for the shift ledger.

Two invariants are carried in every interval value:

* The left endpoint is included and the right endpoint is excluded.
* Both endpoints are civil minute boundaries without a time zone.

A segment records which shift supplied its rate. It also carries the
calendar's week key. Grouping needs the key even if many source shifts
land within the same reporting week.

The integer minute types prevent one common reporting error. Night
minutes are a subset of elapsed minutes. They describe an independent
premium and must never contribute extra elapsed minutes.

Using the value types directly
------------------------------

Construct a source shift from parsed date and time values. The source
line is only used in diagnostics and as a stable tie breaker.

>>> from datetime import datetime
>>> from decimal import Decimal
>>> shift = Shift("A", datetime(2026, 1, 5, 9), datetime(2026, 1, 5, 10), Decimal("12"), 2)
>>> shift.minutes
60
>>> shift.chronologically()[-1]
2

The segment and source use matching endpoint conventions. A segment
ending at the source's end is valid.

>>> chunk = Segment(shift, shift.start, shift.end, shift.start.date())
>>> chunk.shift.rate
Decimal('12')
>>> chunk.minutes
60

Minute arithmetic is componentwise, so the same vector type can be used
to sum the attendance of a week or of a whole report.

>>> Minutes(20, 10, 15) + Minutes(40, 0, 20)
Minutes(regular_minutes=60, overtime_minutes=10, night_minutes=35)
>>> Minutes(20, 10, 15).elapsed
30
>>> Minutes(20, 10, 15).fields()["night_minutes"]
15

Amounts in WeekRow and Report are already integer cents. Builders retain
more precision until each week's row is complete. Renderers require no
access to the source input.

Working with empty and combined minute vectors
---------------------------------------------

The default vector is the neutral value for aggregation. It also
represents the minutes in an empty report. Night minutes can extend
across both base categories without changing elapsed time.

>>> base = Minutes()
>>> first = Minutes(35, 0, 10)
>>> second = Minutes(10, 50, 20)
>>> (base + first + second).values()
(45, 50, 30)
>>> (first + second).elapsed
95
>>> (first + second).fields() == {
...     "regular_minutes": 45, "overtime_minutes": 50, "night_minutes": 30}
True

For a one-hour shift, a half-hour prefix can be used to construct a
week segment. The segment still points to the full source interval.

>>> first_half = Segment(shift, shift.start, datetime(2026, 1, 5, 9, 30), shift.start.date())
>>> first_half.minutes, first_half.shift.minutes
(30, 60)
>>> first_half.shift is shift
True

"""
from dataclasses import dataclass
from datetime import date, datetime
from decimal import Decimal


MINUTE_FIELDS = ("regular_minutes", "overtime_minutes", "night_minutes")
REPORT_FIELDS = ("employee", "week", *MINUTE_FIELDS, "pay")


def elapsed_minutes(start: datetime, end: datetime) -> int:
    """Compute the integer number of civil minutes between two endpoints.

    Minute-aligned timestamps yield exact integer results, even at midnight.
    The signed result lets the caller distinguish an empty or reversed
    interval from a positive-duration interval.
    """
    difference = end - start
    return difference.days * 1440 + difference.seconds // 60


def require_minute_boundary(value: datetime) -> None:
    """Enforce the invariant for direct users of the library value types."""
    if value.tzinfo is not None:
        raise LedgerError("shift times must be local civil times")
    if value.second or value.microsecond:
        raise LedgerError("shift times must be on minute boundaries")


class LedgerError(ValueError):
    """Input that cannot be represented as a valid shift ledger."""


@dataclass(frozen=True)
class Shift:
    """A source shift with the physical line retained for error messages."""

    employee: str
    start: datetime
    end: datetime
    rate: Decimal
    line: int

    def __post_init__(self) -> None:
        require_minute_boundary(self.start)
        require_minute_boundary(self.end)
        if self.start.date() != self.end.date():
            raise LedgerError("shift crosses the date boundary")
        if self.end <= self.start:
            raise LedgerError("end must follow start")

    @property
    def minutes(self) -> int:
        return elapsed_minutes(self.start, self.end)

    def chronologically(self) -> tuple[datetime, datetime, int]:
        """Keep ties stable across Python versions and input iteration styles."""
        return self.start, self.end, self.line


@dataclass(frozen=True)
class Segment:
    """An interval allocated to a civil day and an employee-week."""

    shift: Shift
    start: datetime
    end: datetime
    week: date

    def __post_init__(self) -> None:
        require_minute_boundary(self.start)
        require_minute_boundary(self.end)
        if not self.shift.start <= self.start < self.end <= self.shift.end:
            raise LedgerError("segment outside shift")

    @property
    def minutes(self) -> int:
        return elapsed_minutes(self.start, self.end)


@dataclass(frozen=True)
class Minutes:
    """A minute vector. Night time overlaps the two base categories."""

    regular_minutes: int = 0
    overtime_minutes: int = 0
    night_minutes: int = 0

    def __post_init__(self):
        if min(self.values()) < 0 or self.night_minutes > self.elapsed:
            raise LedgerError("invalid minute totals")

    def values(self) -> tuple[int, int, int]:
        return self.regular_minutes, self.overtime_minutes, self.night_minutes

    @property
    def elapsed(self) -> int:
        return self.regular_minutes + self.overtime_minutes

    def __add__(self, other: "Minutes") -> "Minutes":
        return Minutes(
            self.regular_minutes + other.regular_minutes,
            self.overtime_minutes + other.overtime_minutes,
            self.night_minutes + other.night_minutes,
        )

    def fields(self) -> dict[str, int]:
        return dict(zip(MINUTE_FIELDS, self.values()))


@dataclass(frozen=True)
class WeekRow:
    """One displayed record. Pay has already been rounded to integer cents."""

    employee: str
    week: date
    minutes: Minutes
    cents: int


@dataclass(frozen=True)
class Report:
    """Displayed employee-weeks and their displayed totals."""

    rows: tuple[WeekRow, ...]
    minutes: Minutes
    cents: int
