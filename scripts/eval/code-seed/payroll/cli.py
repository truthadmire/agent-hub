"""Command-line entry point for the payroll report.

The front end has three steps: parse arguments, materialize and
validate the input, and render a completed report. The process returns
a small exit status while the library API uses a typed exception.
Argument errors use the same diagnostic prefix as input errors, so
a calling script can surface either one consistently.

Use a path when input is already a file. Use a single hyphen to
consume the redirected standard input. By reading through the binary
stream before decoding, the command uses UTF-8 in both cases and does
not assume that the invoking terminal's locale happens to match the
CSV file's encoding.

Example: capture a diagnostic
-----------------------------

>>> import contextlib
>>> import io
>>> output, errors = io.StringIO(), io.StringIO()
>>> with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
...     status = main([])
>>> status
2
>>> output.getvalue()
''
>>> errors.getvalue().startswith("payroll: ")
True

Applications that already hold a stream or want typed rows can call
the importer and engine directly. The CLI is responsible for
argument validation, normalizing terminal diagnostics to one line,
and writing the final report.

Keep report generation separate from stdout writes. In a pipeline,
the consumer can use the exit status to distinguish malformed data
from a legitimate report that contains only a zero total.

Using the argument parser separately
------------------------------------

Passing an argument list directly leaves the running process's
arguments untouched. The first positional value is the input source.

>>> arguments(["-"]).input
'-'
>>> arguments(["shift ledger.csv"]).input
'shift ledger.csv'

Redirects and quoting belong to the shell. A filename with embedded
spaces therefore arrives as one argument. Redirection into stdin takes
the dash form instead of inventing a name for the open stream.

The formatter keeps a diagnostic on one line, even when an OS error
contains a path with embedded line breaks.

>>> diagnostic(ValueError("first" + chr(10) + "second"))
'payroll: first second'

"""
import argparse
import io
import sys
from typing import Sequence

from .engine import make_report
from .ingest import read_file, shifts_from_csv
from .model import LedgerError, Shift
from .report import as_text


class ArgumentParser(argparse.ArgumentParser):
    """Share the same one-line error path for options and data."""

    def error(self, message: str) -> None:
        raise LedgerError(message)


def argument_parser() -> ArgumentParser:
    """Build a fresh parser so each invocation has independent options."""
    parser = ArgumentParser(
        prog="payroll",
        description="Calculate weekly pay from shift CSV.",
        allow_abbrev=False,
    )
    parser.add_argument(
        "input",
        metavar="INPUT",
        help="CSV file, or - for standard input",
    )
    return parser


def arguments(argv: Sequence[str] | None) -> argparse.Namespace:
    """Read argv when supplied, otherwise parse the process's arguments."""
    return argument_parser().parse_args(argv)


def read_input(path: str) -> list[Shift]:
    """Apply the source encoding policy consistently at the input boundary."""
    if path != "-":
        return read_file(path)
    try:
        raw = sys.stdin.buffer.read().decode("utf-8")
    except UnicodeError as error:
        raise LedgerError("input is not valid UTF-8") from error
    return shifts_from_csv(io.StringIO(raw, newline=""))


def diagnostic(error: Exception) -> str:
    """Normalize exception text to one line for a calling process."""
    message = " ".join(str(error).splitlines())
    return f"payroll: {message}"


def main(argv: Sequence[str] | None = None) -> int:
    """Run one command and return the application status."""
    try:
        options = arguments(argv)
        shifts = read_input(options.input)
        rendered = as_text(make_report(shifts))
    except (LedgerError, OSError) as error:
        print(diagnostic(error), file=sys.stderr)
        return 2
    sys.stdout.write(rendered)
    return 0


if __name__ == "__main__":
    sys.exit(main())
