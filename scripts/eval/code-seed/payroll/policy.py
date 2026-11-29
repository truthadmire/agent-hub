"""Exact time allocation and compensation for a weekly ledger.

All compensation functions take explicit quantities. They do not read
configuration, environment variables, locale, or state from another
worker. That makes them usable from consumers with different decimal
precision settings.

A minute eligible for overtime still earns the full night supplement
if it falls in the night window. Overtime applies to the base amount.
It does not multiply the night supplement.

Example: compute premium on top of overtime
--------------------------------------------

>>> from decimal import Decimal
>>> part = Minutes(regular_minutes=0, overtime_minutes=30, night_minutes=15)
>>> exact_cents(part, Decimal("12"))
Fraction(960, 1)

The exact amount is 30 minutes at eighteen per hour and 15 minutes at
an additional two units and forty cents per hour. Any later rounding
uses integer arithmetic over the numerator and denominator.

Hourly Decimal rates can carry more precision than a report amount.
Do not turn those rates into cents first. For example, a worker's
source rate can be 12.0075 even though the reported payment has only
two decimal places. Fraction conversion preserves that exact input.

Display functions receive only integer cents. A row with no amount,
a report with no matching employees and a populated zero-total report
all use the same decimal rendering.

>>> display_cents(0)
'0.00'
>>> display_cents(1207)
'12.07'
>>> display_cents(100000)
'1000.00'

The calculation layer can therefore compare exact money and the
reporting layer can compare display values, without converting from
strings back into rounded payroll numbers.

Examples at different input precisions
--------------------------------------

A fifteen-minute ordinary shift at twelve units per hour is exactly
three units. The fraction result intentionally retains any remainder
when a different rate does not divide so evenly.

>>> exact_cents(Minutes(15, 0, 0), Decimal("12"))
Fraction(300, 1)
>>> exact_cents(Minutes(1, 0, 0), Decimal("12.0075"))
Fraction(1601, 80)

Compare a one-hour ordinary shift with a one-hour night shift at the
same rate. Attendance totals stay the same while the premium changes
the exact amount.

>>> regular = Minutes(60, 0, 0)
>>> late = Minutes(60, 0, 60)
>>> regular.elapsed == late.elapsed
True
>>> exact_cents(late, Decimal("12")) - exact_cents(regular, Decimal("12"))
Fraction(240, 1)

"""
from decimal import Decimal
from fractions import Fraction

from .calendar import night_minutes
from .model import Minutes, Segment


REGULAR_ALLOWANCE = 2399
OVERTIME_FACTOR = Fraction(3, 2)
NIGHT_FACTOR = Fraction(1, 5)
MINUTES_PER_HOUR = 60
CENTS_PER_UNIT = 100


def allocate(segment: Segment, regular_used: int) -> Minutes:
    """Allocate the segment against the remaining regular weekly allowance."""
    remaining = max(0, REGULAR_ALLOWANCE - regular_used)
    regular = min(segment.minutes, remaining)
    overtime = segment.minutes - regular
    return Minutes(
        regular_minutes=regular,
        overtime_minutes=overtime,
        night_minutes=night_minutes(segment),
    )


def exact_cents(minutes: Minutes, rate: Decimal) -> Fraction:
    """Include the night premium even where a minute also earns overtime."""
    hourly_cents = Fraction(rate) * CENTS_PER_UNIT
    weighted = (
        minutes.regular_minutes
        + minutes.overtime_minutes * OVERTIME_FACTOR
        + minutes.night_minutes * NIGHT_FACTOR
    )
    return hourly_cents * weighted / MINUTES_PER_HOUR


def rounded_cents(amount: Fraction) -> int:
    """Return a whole number of cents from a nonnegative exact fraction."""
    whole, remainder = divmod(amount.numerator, amount.denominator)
    return whole + (2 * remainder >= amount.denominator)


def display_cents(cents: int) -> str:
    """Format integer cents independently of locale and decimal context."""
    whole, fractional = divmod(cents, CENTS_PER_UNIT)
    return f"{whole}.{fractional:02d}"
