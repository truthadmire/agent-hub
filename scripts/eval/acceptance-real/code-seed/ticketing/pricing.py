"""Ticket pricing and refunds. See README.md, "Pricing" and "Cancellation and refunds"."""
from datetime import timedelta
from decimal import ROUND_HALF_UP, Decimal

EARLY_BIRD_DAYS = 30
EARLY_BIRD_DISCOUNT = Decimal("0.15")
GROUP_SIZE = 10
GROUP_DISCOUNT = Decimal("0.10")


def quote(price_cents, seats, booked_at, starts_at):
    """Total in cents for `seats` tickets booked at `booked_at` for an event starting at `starts_at`."""
    if seats <= 0:
        raise ValueError("seats must be positive")
    total = Decimal(price_cents) * seats
    if starts_at - booked_at >= timedelta(days=EARLY_BIRD_DAYS):
        total *= 1 - EARLY_BIRD_DISCOUNT
    if seats > GROUP_SIZE:
        total *= 1 - GROUP_DISCOUNT
    return int(total.quantize(Decimal("1"), rounding=ROUND_HALF_UP))


def refund(total_cents, cancelled_at, starts_at):
    """Refund in cents for a confirmed booking cancelled at `cancelled_at`."""
    notice = starts_at - cancelled_at
    hours = notice.seconds / 3600
    if hours >= 48:
        share = Decimal(1)
    elif hours >= 24:
        share = Decimal("0.5")
    else:
        share = Decimal(0)
    return int((Decimal(total_cents) * share).quantize(Decimal("1"), rounding=ROUND_HALF_UP))
