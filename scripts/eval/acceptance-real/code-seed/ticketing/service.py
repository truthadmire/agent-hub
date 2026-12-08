"""Booking rules on top of the store."""
from datetime import datetime, timezone

from . import pricing
from .models import CANCELLED, CONFIRMED


class NotFound(Exception):
    pass


class SoldOut(Exception):
    def __init__(self, seats_left):
        super().__init__(f"only {seats_left} seat(s) left")
        self.seats_left = seats_left


class InvalidRequest(Exception):
    pass


def utcnow():
    return datetime.now(timezone.utc)


class TicketService:
    def __init__(self, store, clock=utcnow):
        self.store = store
        self.clock = clock

    def create_event(self, name, starts_at, capacity, price_cents):
        if starts_at.tzinfo is None:
            raise InvalidRequest("starts_at must include a UTC offset")
        if capacity <= 0 or price_cents < 0:
            raise InvalidRequest("capacity must be positive and price non-negative")
        return self.store.add_event(name, starts_at, capacity, price_cents)

    def event(self, event_id):
        event = self.store.event(event_id)
        if event is None:
            raise NotFound(f"event {event_id}")
        return event

    def seats_left(self, event_id):
        event = self.event(event_id)
        return event.capacity - self.store.seats_taken(event_id)

    def list_events(self, upcoming=False):
        events = self.store.events()
        if upcoming:
            now = self.clock().isoformat()
            events = [e for e in events if e.starts_at.isoformat() > now]
        return events

    def book(self, event_id, customer, seats):
        if not customer or seats <= 0:
            raise InvalidRequest("customer and a positive number of seats are required")
        with self.store.transaction():
            event = self.event(event_id)
            now = self.clock()
            if event.starts_at <= now:
                raise InvalidRequest("event has already started")
            left = event.capacity - self.store.seats_taken(event_id)
            if seats > left:
                raise SoldOut(left)
            total = pricing.quote(event.price_cents, seats, now, event.starts_at)
            return self.store.add_booking(event_id, customer, seats, CONFIRMED, total, now)

    def booking(self, booking_id):
        booking = self.store.booking(booking_id)
        if booking is None:
            raise NotFound(f"booking {booking_id}")
        return booking

    def cancel(self, booking_id):
        with self.store.transaction():
            booking = self.booking(booking_id)
            if booking.status == CANCELLED:
                return booking
            event = self.event(booking.event_id)
            amount = pricing.refund(booking.total_cents, self.clock(), event.starts_at)
            self.store.set_status(booking_id, CANCELLED, amount)
            return self.store.booking(booking_id)
