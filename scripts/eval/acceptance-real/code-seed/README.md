# ticketing

A small ticket booking service for a community venue: events, bookings, cancellations and refunds, with a JSON HTTP API. Python 3.11+, standard library only, SQLite storage.

```sh
python3 -m ticketing.api          # serves on 127.0.0.1:8080, data in ticketing.sqlite3
python3 -B -m unittest discover -s tests -t .
```

## Rules

### Pricing
- Prices are integer cents. A booking's total is computed once, when the booking is made, and stored.
- **Early bird**: 15% off when booked at least 30 days before the event starts.
- **Groups**: 10% off for bookings of 10 or more seats. Both discounts can apply (multiplied).
- Totals are rounded half-up to whole cents.

### Capacity
- An event's seats left = capacity minus the seats of its confirmed bookings.
- A booking that asks for more seats than are left is refused with `409 sold_out` and the number of seats left.
- Events that have started cannot be booked.

### Cancellation and refunds
Refunds depend on notice before the event starts:

| Notice | Refund |
|---|---|
| 48 hours or more | 100% |
| 24 hours to under 48 hours | 50% |
| under 24 hours | 0 |

Cancelling an already cancelled booking changes nothing.

### Time
All times are ISO 8601 with a UTC offset. Events may be created with any offset (the venue uses its local `+08:00`); comparisons are by instant, not by text.

## API

| Method and path | Body | Result |
|---|---|---|
| `GET /events` | | `200 {"events": [...]}`; `?upcoming=1` lists only events that have not started |
| `POST /events` | `name`, `starts_at`, `capacity`, `price_cents` | `201` event |
| `GET /events/{id}` | | `200` event with `seats_left` |
| `POST /events/{id}/bookings` | `customer`, `seats` | `201` booking; `409 {"error": "sold_out", "seats_left": n}` |
| `GET /bookings/{id}` | | `200` booking |
| `POST /bookings/{id}/cancel` | | `200` booking with `status: "cancelled"` and `refund_cents` |

A booking is `{id, event_id, customer, seats, status, total_cents, created_at, refund_cents}`; `status` is `confirmed` or `cancelled`. Errors are `{"error": code, ...}` with status 400, 404 or 409.

## Storage
`ticketing/store.py` owns the schema; the version is recorded in the `schema_version` table. The venue's production database was created by release 1.2.0 (schema version 1) and must keep working after upgrades.
