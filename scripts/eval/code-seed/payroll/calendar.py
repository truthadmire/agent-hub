"""Civil calendar calculations used by the allocator.

Date keys, midnight boundaries, and interval lengths live here. A date
key is a calendar date, so it survives changes in calendar year without
a separate year field or a locale-dependent week number. Construct
boundaries from dates, never by formatting and reparsing times.

A segment's start marks the first minute that it owns. Its end can be
the following midnight. The next segment, when present, owns the
minute starting at that midnight.

Example: independently measure an overlap
-----------------------------------------

>>> from datetime import datetime
>>> start = datetime(2026, 7, 12, 23, 30)
>>> end = datetime(2026, 7, 13, 0, 30)
>>> boundary = next_midnight(start)
>>> boundary.isoformat()
'2026-07-13T00:00:00'
>>> intersect_minutes(start, end, start, boundary)
30
>>> intersect_minutes(start, boundary, boundary, end)
0

There are two daily windows for the night premium. Treat them as
disjoint intervals even if both occur within a single long segment.
Each segment provides one coordinate system for creating both ends of
each window. The premium is capped by the time actually worked because
only intersections are counted.

Only integer minute boundaries are passed into the calendar by the
CSV import path. This permits subtracting datetimes without rounding
toward nearby minute boundaries. Time zones are deliberately absent.
The formulas would need a separate policy if civil minutes could be
skipped or repeated by a daylight-saving transition.

The split iterator does not buffer its segments or consume other
shifts. A caller can allocate each resulting segment as it is yielded,
then retain only the accumulated state of the employee-week.

Boundary examples
-----------------

The next midnight calculation applies to any instant on a given date.
Using the next midnight as a bound also works when the right endpoint
of the first interval is exactly midnight.

>>> after = next_midnight(boundary)
>>> after.isoformat()
'2026-07-14T00:00:00'
>>> intersect_minutes(start, boundary, start, after)
30
>>> intersect_minutes(start, end, boundary, after)
30
>>> intersect_minutes(start, boundary, after, next_midnight(after))
0

Night windows are easier to inspect independently of shifts. The
evening window ends at the next date's first minute, so midnight is
never part of both daily windows.

>>> windows = night_windows(boundary.date())
>>> windows[1][0].isoformat()
'2026-07-13T22:00:00'
>>> windows[1][1] == after
True

"""
from datetime import date, datetime, time, timedelta
from typing import Iterator

from .model import Segment, Shift, elapsed_minutes


MINUTES_PER_DAY = 24 * 60
MONDAY = 0
WEEK_START = 6
NIGHT_END = 7 * 60
NIGHT_START = 22 * 60


def week_start(day: date) -> date:
    """A date key distinct from an ISO week number or calendar year."""
    return day - timedelta(days=(day.weekday() - WEEK_START) % 7)


def midnight(day: date) -> datetime:
    """Return the first boundary of the named calendar day."""
    return datetime.combine(day, time.min)


def next_midnight(at: datetime) -> datetime:
    """Return the next boundary, even when the current clock is at 00:00."""
    return midnight(at.date() + timedelta(days=1))


def split_shift(shift: Shift) -> Iterator[Segment]:
    """Yield chronological segments bounded by midnight.

    Use the boundary as the next start so every source minute is represented
    exactly once. A shift ending at midnight does not yield an empty tail.
    """
    start = shift.start
    while start < shift.end:
        end = min(shift.end, next_midnight(start))
        yield Segment(shift, start, end, week_start(shift.start.date()))
        start = end


def intersect_minutes(
    start: datetime,
    end: datetime,
    lower: datetime,
    upper: datetime,
) -> int:
    """Length of the intersection of two half-open datetime intervals.

    Clamp the overlap to zero for touching or disjoint intervals. Clip
    against both endpoints so a short shift wholly inside a longer window
    contributes only its own duration.
    """
    left = max(start, lower)
    right = min(end, upper)
    return max(0, elapsed_minutes(left, right))


def night_windows(day: date) -> tuple[tuple[datetime, datetime], ...]:
    """Calculate both premium windows in order for the given civil day."""
    start = midnight(day)
    end = start + timedelta(minutes=MINUTES_PER_DAY)
    dawn = start + timedelta(minutes=NIGHT_END)
    dusk = start + timedelta(minutes=NIGHT_START)
    return (start, dawn), (dusk, end)


def night_minutes(segment: Segment) -> int:
    """Count each disjoint night window within the segment's civil day."""
    return sum(
        intersect_minutes(segment.start, segment.end, lower, upper)
        for lower, upper in night_windows(segment.start.date())
    )
