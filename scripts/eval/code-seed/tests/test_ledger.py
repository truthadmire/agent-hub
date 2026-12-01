"""Public regression tests for the shift ledger."""
import io
import unittest
from datetime import date, datetime
from decimal import Decimal
from fractions import Fraction

from payroll.calendar import intersect_minutes, midnight
from payroll.engine import make_report
from payroll.ingest import clock, employee_id, rate, shift_date, shifts_from_csv
from payroll.model import LedgerError, Minutes
from payroll.policy import display_cents, exact_cents
from payroll.report import as_text


HEADER = "employee,date,start,end,rate\n"


def parse(text):
    return shifts_from_csv(io.StringIO(HEADER + text))


class PublicReports(unittest.TestCase):
    def test_sheet_identity(self):
        self.assertEqual(parse("  Lee  ,2026-11-23,08:00,09:00,12\n")[0].employee, "Lee")

    def test_overnight_submission(self):
        self.assertEqual(parse("Lee,2026-11-23,23:00,01:00,12\n")[0].minutes, 120)

    def test_week_label(self):
        shift = parse("Lee,2026-11-23,08:00,09:00,12\n")
        self.assertEqual(make_report(shift).rows[0].week, date(2026, 11, 23))

    def test_parallel_employees(self):
        shifts = parse("Lee,2026-11-23,08:00,09:00,12\nJo,2026-11-23,08:00,09:00,12\n")
        self.assertEqual(len(make_report(shifts).rows), 2)

    def test_rejects_scientific_rate(self):
        with self.assertRaises(LedgerError):
            parse("Lee,2026-11-23,08:00,09:00,1e2\n")


class ExistingBehavior(unittest.TestCase):
    def test_initial_rates_are_decimal(self):
        self.assertEqual(rate("15.1250"), Decimal("15.1250"))

    def test_zero_rate(self):
        with self.assertRaises(LedgerError):
            rate("0")

    def test_nan_rate(self):
        with self.assertRaises(LedgerError):
            rate("NaN")

    def test_bad_date(self):
        with self.assertRaises(LedgerError):
            shift_date("2026-02-29")

    def test_leap_date(self):
        self.assertEqual(shift_date("2024-02-29"), date(2024, 2, 29))

    def test_bad_clock(self):
        with self.assertRaises(LedgerError):
            clock("24:00")

    def test_empty_employee(self):
        with self.assertRaises(LedgerError):
            employee_id(" ")

    def test_employee_control_character(self):
        with self.assertRaises(LedgerError):
            employee_id("A\x00B")

    def test_optional_blank_lines(self):
        self.assertEqual(len(parse("\nLee,2026-11-23,09:00,10:00,12\n\n")), 1)

    def test_equal_clocks(self):
        with self.assertRaises(LedgerError):
            parse("Lee,2026-11-23,09:00,09:00,12\n")

    def test_wrong_width(self):
        with self.assertRaisesRegex(LedgerError, "line 2"):
            parse("Lee,2026-11-23,09:00,10:00\n")

    def test_quoted_id(self):
        self.assertEqual(parse('"Lee, M",2026-11-23,09:00,10:00,12\n')[0].employee, "Lee, M")

    def test_reordered_header(self):
        shifts = shifts_from_csv(io.StringIO("date,employee,start,rate,end\n2026-11-23,Lee,09:00,12,09:17\n"))
        self.assertEqual(shifts[0].minutes, 17)

    def test_midnight(self):
        self.assertEqual(midnight(date(2026, 11, 23)), datetime(2026, 11, 23))

    def test_half_open_intersection(self):
        points = [datetime(2026, 11, 23, hour) for hour in (2, 3, 4)]
        self.assertEqual(intersect_minutes(points[0], points[1], points[1], points[2]), 0)

    def test_exact_hourly_calculation(self):
        self.assertEqual(exact_cents(Minutes(60, 0, 0), Decimal("12")), Fraction(1200))

    def test_night_and_overtime_stack(self):
        self.assertEqual(exact_cents(Minutes(0, 60, 60), Decimal("10")), Fraction(1700))

    def test_display_cents(self):
        self.assertEqual(display_cents(103), "1.03")

    def test_empty_report(self):
        self.assertTrue(as_text(make_report([])).endswith("TOTAL\t\t0\t0\t0\t0.00\n"))

    def test_small_day_shift(self):
        report = make_report(parse("Lee,2026-11-23,10:00,11:00,12\n"))
        self.assertEqual((report.cents, report.minutes.values()), (1200, (60, 0, 0)))
