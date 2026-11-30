"""Domain objects. Times are timezone-aware datetimes; prices are integer cents."""
from dataclasses import dataclass, field
from datetime import datetime
from typing import Optional

CONFIRMED = "confirmed"
CANCELLED = "cancelled"


@dataclass
class Event:
    id: int
    name: str
    starts_at: datetime
    capacity: int
    price_cents: int

    def to_dict(self):
        return {"id": self.id, "name": self.name, "starts_at": self.starts_at.isoformat(),
                "capacity": self.capacity, "price_cents": self.price_cents}


@dataclass
class Booking:
    id: int
    event_id: int
    customer: str
    seats: int
    status: str
    total_cents: int
    created_at: datetime
    refund_cents: Optional[int] = field(default=None)

    def to_dict(self):
        return {"id": self.id, "event_id": self.event_id, "customer": self.customer, "seats": self.seats,
                "status": self.status, "total_cents": self.total_cents,
                "created_at": self.created_at.isoformat(), "refund_cents": self.refund_cents}
