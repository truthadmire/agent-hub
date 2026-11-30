# Open issues (exported from the tracker, milestone 1.3.0)

## #142 Waitlist for sold-out events  (feature, from the venue manager)

Popular concerts sell out and people email us asking to be told if seats free up. We'd like a waitlist.

- When someone asks for more seats than are left, they can opt in to the waitlist by sending `"waitlist": true` with the booking. They then get a booking with status `waitlisted` (HTTP 201) instead of the 409. Without the flag nothing changes: still 409.
- Waitlisted seats don't take capacity.
- When a confirmed booking is cancelled, the freed seats go to the waitlist in the order people joined it. A waitlisted booking is only promoted if *all* its seats fit — we never split a party. If the first one in line doesn't fit, check the next one (a smaller party behind a big one can get in), but the big one keeps its place in line for the next cancellation. Keep promoting until nobody else fits.
- A promoted booking becomes `confirmed`, keeps the price it was quoted when it joined the waitlist, and should show when it was promoted: add `promoted_at` to the booking JSON (null for bookings that were never on the waitlist).
- Cancelling a waitlisted booking just takes it off the list: `cancelled`, refund 0, and it doesn't free any seats.
- On `GET /events/{id}`, show `waitlist_count` (number of waitlisted bookings) next to `seats_left`.
- Our production database is from 1.2.0 — it has to keep working.

## #139 "Upcoming" list shows concerts that already started  (bug)

Reported 2026-11-20 by front desk: at 10:30 Beijing time the "upcoming" list still had the 09:00 matinee (created as `2026-11-20T09:00:00+08:00`).

## #140 Refunds wrong for early cancellations  (bug)

A customer who cancelled four days before the show got no refund at all. Cancelling 3 hours before also gives nothing, which is right. Looks like anything over a day is off.

## #141 Group discount not applied to a group of exactly 10  (bug)

A school booked 10 seats and paid full price. Our terms say groups of 10 or more.
