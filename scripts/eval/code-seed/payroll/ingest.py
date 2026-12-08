"""Convert CSV text into validated source shifts.

The reader consumes Unicode with one field value for each header entry.
The path boundary controls how bytes become text. The record boundary
controls how text becomes typed data. Keeping those steps apart lets the
file and stdin commands use the same record validation.

Shape errors are checked before fields. For example, a row with a
missing end time and a malformed rate reports the wrong column count.
A CSV quoting error identifies the parser's physical line, which is
also useful if an editor has written a quoted record over several lines.
Dates and times use strict ASCII layouts before their semantic checks.

Example: embed this reader in a larger program
---------------------------------------------

Use a caller-owned stream when the input is already decoded. Use an
open file with newline translation disabled when the content may
contain embedded line endings.

>>> import io
>>> header = "rate,date,employee,start,end"
>>> row = '14.5,2026-05-04,"Chen, Riley",09:00,09:15'
>>> source = io.StringIO(header + chr(10) + row + chr(10))
>>> item, = shifts_from_csv(source)
>>> (item.employee, item.minutes, item.line)
('Chen, Riley', 15, 2)
>>> source.closed
False

Header and row strings are deliberately kept separate in this example.
The comma in the employee ID uses CSV quoting and is a single field.
The date, start, and end are not combined until their syntax is checked.

The caller should surface a LedgerError for malformed input. The reader
does not compute pay, sort shifts, or discard duplicates. A second
stage validates the chronological collection before taking any money
or attendance totals. Thus a parseable pair of overlapping shifts can
be diagnosed with both physical line numbers.

The maximum accepted date is a source date. A valid overnight shift at
the end of the supported range can still include the next calendar day.
The calendar layer operates on the resulting datetime values rather
than reapplying source input rules.

Reading physical records incrementally
--------------------------------------

Use the lower-level iterator to inspect field shape without allocation.
The physical line counter accounts for blank lines before or between
records. Each field retains its original text for typed validation.

>>> document = header + chr(10) * 2 + row + chr(10)
>>> line, fields = next(records(io.StringIO(document)))
>>> line
3
>>> fields["rate"], fields["end"]
('14.5', '09:15')

A row iterator can report errors lazily. A program that requires an
all-or-nothing import should materialize the iterator before doing
anything with individual rows.

>>> invalid = row.replace("09:15", "09:61")
>>> source = io.StringIO(header + chr(10) + row + chr(10) + invalid)
>>> shifts = iter_shifts(source)
>>> next(shifts).line
2
>>> next(shifts)
Traceback (most recent call last):
...
payroll.model.LedgerError: line 3: invalid clock time

"""
import csv
import re
from datetime import date, datetime, time, timedelta
from decimal import Decimal, InvalidOperation
from pathlib import Path
from typing import Iterator, TextIO

from .model import LedgerError, Shift


COLUMNS = ("employee", "date", "start", "end", "rate")
DATE_PATTERN = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
CLOCK_PATTERN = re.compile(r"[0-9]{2}:[0-9]{2}")
RATE_PATTERN = re.compile(r"[0-9]{1,5}(?:\.[0-9]{1,4})?")
LOW_DATE = date(1900, 1, 1)
HIGH_DATE = date(2099, 12, 31)


def employee_id(field: str) -> str:
    """Return the identifier stored in the source shift.

    Reject control characters before they can reach either a terminal
    or a tabular consumer. Unicode letters and punctuation are valid.
    """
    if not field.strip():
        raise LedgerError("employee cannot be empty")
    if any(ord(char) < 32 or ord(char) == 127 for char in field):
        raise LedgerError("employee contains a control character")
    return field


def shift_date(field: str) -> date:
    """Parse the source date and check the supported inclusive range."""
    if not DATE_PATTERN.fullmatch(field):
        raise LedgerError("date must be YYYY-MM-DD")
    try:
        value = date.fromisoformat(field)
    except ValueError as error:
        raise LedgerError("invalid date") from error
    if not LOW_DATE <= value <= HIGH_DATE:
        raise LedgerError("date outside supported range")
    return value


def clock(field: str) -> time:
    """Parse one minute-aligned clock value."""
    if not CLOCK_PATTERN.fullmatch(field):
        raise LedgerError("time must be HH:MM")
    if int(field[:2]) >= 24:
        raise LedgerError("invalid clock time")
    try:
        return time.fromisoformat(field)
    except ValueError as error:
        raise LedgerError("invalid clock time") from error


def rate(field: str) -> Decimal:
    """Strict decimal syntax avoids precision and locale ambiguities."""
    try:
        value = Decimal(field)
    except InvalidOperation as error:
        raise LedgerError("invalid hourly rate") from error
    if not value.is_finite() or not 0 < value < 100000:
        raise LedgerError("hourly rate outside supported range")
    return value


def shift_from_fields(fields: dict[str, str], line: int) -> Shift:
    """Construct a typed shift from one ordered or reordered input row."""
    employee = employee_id(fields["employee"])
    day = shift_date(fields["date"])
    start = datetime.combine(day, clock(fields["start"]))
    end = datetime.combine(day, clock(fields["end"]))
    return Shift(employee, start, end, rate(fields["rate"]), line)


def checked_header(reader):
    """Require each named column exactly once, retaining the caller's order."""
    for header in reader:
        if header:
            break
    else:
        raise LedgerError("missing header")
    if len(header) != len(COLUMNS) or set(header) != set(COLUMNS):
        raise LedgerError("header must contain employee,date,start,end,rate")
    return header


def records(stream: TextIO) -> Iterator[tuple[int, dict[str, str]]]:
    """Yield the physical end line and the original fields of each record.

    This iterator owns CSV syntax and row shape. Field validation happens
    after it yields so callers can perform it without carrying reader state.
    """
    reader = csv.reader(stream, strict=True)
    try:
        header = checked_header(reader)
        for row in reader:
            if not row:
                continue
            line = reader.line_num
            if len(row) != len(header):
                raise LedgerError(f"line {line}: wrong number of columns")
            yield line, dict(zip(header, row))
    except csv.Error as error:
        raise LedgerError(f"line {reader.line_num}: malformed CSV") from error


def iter_shifts(stream: TextIO) -> Iterator[Shift]:
    """Attach the physical line when a typed column fails validation.

    The stream belongs to the caller and remains open. Reading may stop at
    the first invalid record because the calculation requires all records
    to be valid before it emits output.
    """
    for line, fields in records(stream):
        try:
            yield shift_from_fields(fields, line)
        except LedgerError as error:
            raise LedgerError(f"line {line}: {error}") from error


def shifts_from_csv(stream: TextIO) -> list[Shift]:
    """Read all shifts from a Unicode stream with newline translation off."""
    return list(iter_shifts(stream))


def read_file(path: str | Path) -> list[Shift]:
    """Read a UTF-8 CSV file and convert an encoding error to a ledger error."""
    try:
        with Path(path).open(encoding="utf-8", newline="") as stream:
            return shifts_from_csv(stream)
    except UnicodeError as error:
        raise LedgerError("input is not valid UTF-8") from error
