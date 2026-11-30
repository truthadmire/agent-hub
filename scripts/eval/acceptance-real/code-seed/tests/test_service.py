import unittest
from datetime import datetime, timedelta, timezone

from ticketing.api import App
from ticketing.service import InvalidRequest, SoldOut, TicketService
from ticketing.store import Store

NOW = datetime(2027, 2, 1, 12, 0, tzinfo=timezone.utc)


class Clock:
    def __init__(self, now):
        self.now = now

    def __call__(self):
        return self.now


class ServiceTests(unittest.TestCase):
    def setUp(self):
        self.clock = Clock(NOW)
        self.service = TicketService(Store(), clock=self.clock)
        self.event = self.service.create_event("Quartet", NOW + timedelta(days=5), 4, 3000)

    def test_booking_reduces_seats_left(self):
        self.service.book(self.event.id, "ana", 3)
        self.assertEqual(self.service.seats_left(self.event.id), 1)

    def test_overbooking_is_refused(self):
        self.service.book(self.event.id, "ana", 3)
        with self.assertRaises(SoldOut) as caught:
            self.service.book(self.event.id, "ben", 2)
        self.assertEqual(caught.exception.seats_left, 1)

    def test_cancel_frees_seats(self):
        booking = self.service.book(self.event.id, "ana", 4)
        self.service.cancel(booking.id)
        self.assertEqual(self.service.seats_left(self.event.id), 4)

    def test_cannot_book_started_event(self):
        self.clock.now = NOW + timedelta(days=6)
        with self.assertRaises(InvalidRequest):
            self.service.book(self.event.id, "ana", 1)

    def test_events_require_offset(self):
        with self.assertRaises(InvalidRequest):
            self.service.create_event("Naive", datetime(2027, 3, 1, 19, 0), 10, 100)


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.service = TicketService(Store(), clock=Clock(NOW))
        self.app = App(self.service)
        status, event = self.app.handle("POST", "/events", {"name": "Choir", "starts_at": "2027-02-10T19:00:00+00:00",
                                                            "capacity": 2, "price_cents": 1500})
        self.assertEqual(status, 201)
        self.event_id = event["id"]

    def test_book_and_read(self):
        status, booking = self.app.handle("POST", f"/events/{self.event_id}/bookings", {"customer": "ana", "seats": 2})
        self.assertEqual((status, booking["status"]), (201, "confirmed"))
        status, event = self.app.handle("GET", f"/events/{self.event_id}")
        self.assertEqual(event["seats_left"], 0)

    def test_sold_out_is_409(self):
        self.app.handle("POST", f"/events/{self.event_id}/bookings", {"customer": "ana", "seats": 2})
        status, body = self.app.handle("POST", f"/events/{self.event_id}/bookings", {"customer": "ben", "seats": 1})
        self.assertEqual((status, body["error"], body["seats_left"]), (409, "sold_out", 0))

    def test_unknown_route(self):
        self.assertEqual(self.app.handle("GET", "/nope")[0], 404)


if __name__ == "__main__":
    unittest.main()
