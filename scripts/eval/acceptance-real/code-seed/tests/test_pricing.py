import unittest
from datetime import datetime, timedelta, timezone

from ticketing import pricing

START = datetime(2027, 3, 1, 19, 0, tzinfo=timezone.utc)


class QuoteTests(unittest.TestCase):
    def test_regular_price(self):
        self.assertEqual(pricing.quote(2500, 2, START - timedelta(days=3), START), 5000)

    def test_early_bird(self):
        self.assertEqual(pricing.quote(2000, 1, START - timedelta(days=45), START), 1700)

    def test_group_discount_for_large_groups(self):
        self.assertEqual(pricing.quote(1000, 12, START - timedelta(days=3), START), 10800)

    def test_rejects_non_positive_seats(self):
        with self.assertRaises(ValueError):
            pricing.quote(1000, 0, START, START)


class RefundTests(unittest.TestCase):
    def test_late_cancellation_gets_nothing(self):
        self.assertEqual(pricing.refund(5000, START - timedelta(hours=3), START), 0)


if __name__ == "__main__":
    unittest.main()
