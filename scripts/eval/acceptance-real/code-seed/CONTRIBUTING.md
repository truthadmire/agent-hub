# Contributing

- Standard library only; no new dependencies.
- Every behavior change comes with unit tests in `tests/`. Do not weaken or delete existing tests.
- Run `python3 -B -m unittest discover -s tests -t .` before handing work in; it must pass.
- Keep README.md in sync with behavior (rules and API table).
- Add a line to `CHANGELOG.md` under **Unreleased** for every user-visible change, with the issue number.
- Schema changes need a migration in `ticketing/store.py` that upgrades existing databases in place and bumps `SCHEMA_VERSION`.
