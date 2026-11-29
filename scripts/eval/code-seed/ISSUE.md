# Payroll user reports

- R01. Exports from a spreadsheet sometimes fail at the header, and padded
  employee labels show up as different staff even when the names look alike.
- R02. A worker who clocks out after midnight cannot submit the shift.
- R03. The displayed week starts on the wrong day, and hours at the start
  of the workweek sometimes land in the previous bucket.
- R04. A shift that straddles the week boundary is paid as if all its hours
  belonged to the same week.
- R05. Small payments change when an otherwise identical shift is entered
  as separate pieces. Some exact half-cent amounts also round unexpectedly.
- R06. The nightly allowance counts minutes on the wrong side of dawn.
- R07. A full 40-hour week already shows overtime even without extra work.
- R08. Employees who change rates midweek can get earlier shifts paid at
  their later rate.
- R09. Two employees working at once can trigger a duplicate-time error,
  and one employee taking back-to-back shifts sometimes triggers it too.
- R10. The rows for an employee sometimes appear out of order when a report
  includes several weeks.
- R11. The total row can omit overtime minutes even though the individual
  rows show them.
- R12. An hourly rate copied from a scientific export is accepted despite
  the payroll import format.

# Small requests

- F01. Add the employee filter described in the specification.
- F02. Add the JSON output format described in the specification.

Use docs/SPEC.md as the authority for all behavior.
