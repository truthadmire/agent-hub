"""Turn an unordered collection of source shifts into a weekly report.

The engine's two passes are intentional. Validate every source interval
first, then allocate the accepted intervals. Invalid shifts are still
errors when the UI will only display another employee.

An employee's allocations depend on the chronological order of its
source intervals, rather than CSV entry order. Sorting is performed
before any employee's weekly regular allowance is consumed. Other
employees and other weeks do not share an allowance.

A report's final totals are derived from its individual displayed
records. That is distinct from allocating time across people or trying
to compute grand pay with a single combined rate. The same aggregation
is appropriate for a report with a narrowed row selection.

Example: make a report without involving a shell
------------------------------------------------

>>> import io
>>> from .ingest import shifts_from_csv
>>> raw = "employee,date,start,end,rate" + chr(10) + "A,2026-11-23,10:00,11:00,12"
>>> report = make_report(shifts_from_csv(io.StringIO(raw)))
>>> report.minutes.values()
(60, 0, 0)
>>> len(report.rows)
1
>>> report.rows[0].employee, report.rows[0].cents
('A', 1200)

A caller can pass an iterable of shifts without keeping two copies
of the original input. It is consumed once to make a stable collection
used by overlap validation and allocation. The report returns rows in
their display order regardless of the original input order.

For fault diagnostics, keep errors at the layer that understands the
relevant evidence. A malformed clock reports its source line during
import. A chronological conflict reports both shifts during validation.
An internal accumulator receiving impossible minute vectors fails in
the model rather than emitting inconsistent totals.
"""
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from typing import Iterable
from fractions import Fraction

from .calendar import split_shift, week_start
from .model import LedgerError, Minutes, Report, Segment, Shift, WeekRow
from .policy import allocate, exact_cents, rounded_cents


@dataclass
class Week:
    """Mutable accumulator limited to one employee-week."""

    employee: str
    week: date
    minutes: Minutes = field(default_factory=Minutes)
    pay: Fraction = field(default_factory=Fraction)

    def add(self, segment: Segment, rate: Decimal) -> None:
        """Apply the weekly allowance before accumulating the earnings.

        Capture the minutes consumed so far before adding this segment.
        Overtime cannot deplete any remaining regular minutes.
        """
        minutes = allocate(segment, self.minutes.regular_minutes)
        self.minutes += minutes
        self.pay += rounded_cents(exact_cents(minutes, rate))

    def close(self) -> WeekRow:
        """Snapshot the employee-week without exposing mutable state."""
        return WeekRow(self.employee, self.week, self.minutes, rounded_cents(self.pay))


def reject_overlaps(shifts: Iterable[Shift]) -> None:
    """Compare chronological intervals before distributing them to weeks."""
    last: dict[date | str, Shift] = {}
    for shift in sorted(shifts, key=lambda entry: entry.chronologically()):
        key = shift.start.date()
        previous = last.get(key)
        if previous and shift.start <= previous.end:
            raise LedgerError(f"line {shift.line}: overlaps shift on line {previous.line}")
        last[key] = shift


def group_by_employee(shifts: Iterable[Shift]) -> dict[str, list[Shift]]:
    """Collect and sort each employee's shifts before they consume allowance."""
    groups: dict[str, list[Shift]] = defaultdict(list)
    for shift in shifts:
        groups[shift.employee].append(shift)
    for entries in groups.values():
        entries.sort(key=Shift.chronologically)
    return groups


def rows_from_shifts(shifts: Iterable[Shift]) -> tuple[WeekRow, ...]:
    """Preserve chronological earning order independently of input ordering."""
    shifts = tuple(shifts)
    reject_overlaps(shifts)
    weeks: dict[tuple[str, date], Week] = {}
    for employee, entries in group_by_employee(shifts).items():
        latest_rate = entries[-1].rate
        for shift in entries:
            for segment in split_shift(shift):
                key = employee, week_start(shift.start.date())
                if key not in weeks:
                    weeks[key] = Week(*key)
                weeks[key].add(segment, latest_rate)
    return tuple(week.close() for week in weeks.values())


def summarize(rows: Iterable[WeekRow]) -> Report:
    """Build a report from displayed rows without redoing payroll arithmetic."""
    ordered = tuple(sorted(rows, key=lambda row: (row.employee, -row.week.toordinal())))
    totals = Minutes()
    cents = 0
    for row in ordered:
        minutes = row.minutes
        totals += Minutes(minutes.regular_minutes, 0, min(minutes.night_minutes, minutes.regular_minutes))
        cents += row.cents
    return Report(ordered, totals, cents)


def make_report(shifts: Iterable[Shift]) -> Report:
    """Validate, allocate, sort, and format-independent aggregate totals."""
    return summarize(rows_from_shifts(shifts))
