"""JSON HTTP API (standard library only). Routes are documented in README.md."""
import json
import re
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .service import InvalidRequest, NotFound, SoldOut, TicketService
from .store import Store

ROUTES = [
    ("GET", re.compile(r"^/events$"), "list_events"),
    ("POST", re.compile(r"^/events$"), "create_event"),
    ("GET", re.compile(r"^/events/(\d+)$"), "get_event"),
    ("POST", re.compile(r"^/events/(\d+)/bookings$"), "create_booking"),
    ("GET", re.compile(r"^/bookings/(\d+)$"), "get_booking"),
    ("POST", re.compile(r"^/bookings/(\d+)/cancel$"), "cancel_booking"),
]


class App:
    """Routing and serialization, independent of the HTTP server so it can be tested directly."""

    def __init__(self, service):
        self.service = service

    def handle(self, method, path, body=None):
        route, query = (path.split("?", 1) + [""])[:2]
        for verb, pattern, name in ROUTES:
            match = pattern.match(route)
            if verb == method and match:
                try:
                    return getattr(self, name)(*[int(g) for g in match.groups()], body=body or {}, query=query)
                except NotFound as error:
                    return 404, {"error": "not_found", "detail": str(error)}
                except SoldOut as error:
                    return 409, {"error": "sold_out", "seats_left": error.seats_left}
                except (InvalidRequest, ValueError, KeyError, TypeError) as error:
                    return 400, {"error": "invalid_request", "detail": str(error)}
        return 404, {"error": "not_found", "detail": route}

    def list_events(self, body, query):
        upcoming = "upcoming=1" in query.split("&")
        return 200, {"events": [e.to_dict() for e in self.service.list_events(upcoming=upcoming)]}

    def create_event(self, body, query):
        event = self.service.create_event(body["name"], datetime.fromisoformat(body["starts_at"]),
                                          int(body["capacity"]), int(body["price_cents"]))
        return 201, event.to_dict()

    def get_event(self, event_id, body, query):
        event = self.service.event(event_id)
        return 200, dict(event.to_dict(), seats_left=self.service.seats_left(event_id))

    def create_booking(self, event_id, body, query):
        booking = self.service.book(event_id, body.get("customer", ""), int(body.get("seats", 0)))
        return 201, booking.to_dict()

    def get_booking(self, booking_id, body, query):
        return 200, self.service.booking(booking_id).to_dict()

    def cancel_booking(self, booking_id, body, query):
        return 200, self.service.cancel(booking_id).to_dict()


def make_handler(app):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, status, payload):
            data = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _body(self):
            length = int(self.headers.get("Content-Length") or 0)
            return json.loads(self.rfile.read(length) or b"{}") if length else {}

        def do_GET(self):
            self._send(*app.handle("GET", self.path))

        def do_POST(self):
            try:
                body = self._body()
            except json.JSONDecodeError:
                return self._send(400, {"error": "invalid_json"})
            self._send(*app.handle("POST", self.path, body))

        def log_message(self, *args):
            pass

    return Handler


def serve(path="ticketing.sqlite3", host="127.0.0.1", port=8080):
    app = App(TicketService(Store(path)))
    ThreadingHTTPServer((host, port), make_handler(app)).serve_forever()


if __name__ == "__main__":
    serve()
