"""Format immutable payroll results without reopening the input.

A report is a sequence of employee-week rows plus totals. The
formatting functions do not re-sort rows or derive earnings. They rely
on the engine to supply rounded cents and minute vectors, and on the
importer to have checked data that could break a text field.

A row dictionary is useful for any machine-oriented renderer. It has
the same column names as the default tabular report. A totals dictionary
omits employee and week; the text format inserts those two labels at
the final presentation step.

Example: format a known result
-------------------------------

>>> from datetime import date
>>> from .model import Minutes, Report, WeekRow
>>> minutes = Minutes(30, 0, 15)
>>> row = WeekRow("A", date(2026, 11, 23), minutes, 660)
>>> sheet = Report((row,), minutes, 660)
>>> row_fields(row)["week"], row_fields(row)["pay"]
('2026-11-23', '6.60')
>>> totals_fields(sheet)["night_minutes"]
15
>>> as_text(sheet).splitlines()[-1].split(chr(9))
['TOTAL', '', '30', '0', '15', '6.60']

The text renderer returns a string rather than writing in place. A
caller can decide where and when to send it. In particular, the CLI
can stop on an input or argument error without leaving a partial row or
partial header on stdout.

The total row exists even when the result contains no employee-week
records. This lets tabular consumers read the header and total
without testing an alternate output schema.

Consuming individual text records
----------------------------------

The text line iterator produces one record at a time. The convenience
function joins those records with line terminators. The tabular schema
has six positions in both the header and every body record.

>>> header, body, total = text_lines(sheet)
>>> len(header.split(chr(9))), len(body.split(chr(9))), len(total.split(chr(9)))
(6, 6, 6)
>>> header.split(chr(9))[-3:]
['overtime_minutes', 'night_minutes', 'pay']
>>> body.split(chr(9))[:2]
['A', '2026-11-23']

Formatting does not mutate the report. Reusing it for another report
consumer still provides the original integer cents and minute values.

>>> as_text(sheet) == chr(10).join((header, body, total)) + chr(10)
True
>>> sheet.rows[0].cents
660

"""
from typing import Iterator

from .model import REPORT_FIELDS, Report, WeekRow
from .policy import display_cents


def row_fields(row: WeekRow) -> dict[str, str | int]:
    """Return the displayed values in one named employee-week row."""
    return {
        "employee": row.employee,
        "week": row.week.isoformat(),
        **row.minutes.fields(),
        "pay": display_cents(row.cents),
    }


def totals_fields(report: Report) -> dict[str, str | int]:
    """Return only numeric display fields aggregated over rows."""
    return {**report.minutes.fields(), "pay": display_cents(report.cents)}


def text_line(fields: dict[str, str | int]) -> str:
    """Follow the declared header order independently of key insertion."""
    return "\t".join(str(fields[key]) for key in REPORT_FIELDS)


def text_records(report: Report) -> Iterator[dict[str, str | int]]:
    """Yield display rows followed by the total using the same field layout."""
    for row in report.rows:
        yield row_fields(row)
    yield {
        "employee": "TOTAL",
        "week": "",
        **totals_fields(report),
    }


def text_lines(report: Report) -> Iterator[str]:
    """Render the header and records without line terminators."""
    yield "\t".join(REPORT_FIELDS)
    for fields in text_records(report):
        yield text_line(fields)


def as_text(report: Report) -> str:
    """A stable, newline-terminated format for both terminals and scripts."""
    return "\n".join(text_lines(report)) + "\n"
