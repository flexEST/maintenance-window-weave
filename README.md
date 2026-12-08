# Maintenance Window Weave

Find deployment windows for a **multi-phase runbook**, without assuming everyone has to be on call for every step. Feed it the search horizon, team availability, resource freeze windows, and when external prerequisites are ready. It returns all valid start ranges, the earliest concrete timeline, and a constraint-by-constraint trace that shows where candidate starts disappeared.

```sh
perl weave.pl examples/payments-cutover.json
prove -v t
```

Requires Perl 5.30 or newer with its core modules. No dependencies, network access, or calendar writes. Use `-` in place of the filename for JSON on stdin.

## Demo

In the synthetic payments cutover, prepare needs the database team, cutover also needs payments staff and the gateway, and verification needs QA and payments. A snapshot must be ready plus 20 minutes before cutover starts. The gateway is frozen from 06:20 to 06:40 UTC.

The 70-minute runbook can start at any minute **05:20–05:25 UTC** or **06:20–06:50 UTC**. At the earliest start, prepare runs 05:20–05:40, cutover 05:40–06:15, and verify 06:15–06:30. At 05:25, cutover ends exactly as the gateway freeze begins; at 06:20, the prepare phase may run while the gateway is frozen.

## Input

- `horizon`: two minute-resolution UTC timestamps, e.g. `["2026-12-13T05:00Z","2026-12-13T09:00Z"]`. All activity must fit inside.
- `teams`: map of team names to arrays of their coverage intervals; overlapping and adjacent coverage merges.
- `blackouts`: map of resource names to their freeze intervals. A phase only obeys the resource freezes it names.
- `global_blackouts` (optional): intervals during which no phase may run.
- `prerequisites` (optional): map of externally completed work, each with `ready_at` and optional `buffer_min`.
- `phases`: ordered, contiguous phases with a unique `id`, positive integer `duration_min`, and optional arrays `teams`, `resources`, and `requires`. Every referenced team must cover the whole phase and every prerequisite must be ready by its start.

Coverage and freeze intervals are half-open: an operation can finish exactly when a freeze begins, and restart exactly when it ends. The result's `start_ranges.first/last` are both inclusive. The trace lists how many minute-aligned starts remain after each constraint, and `blocking_constraint` identifies the first constraint that eliminates the rest (not necessarily the only one that needs to change).

Exit codes: **0** has a feasible start, **1** valid plan with no feasible start (JSON still emitted), **2** invalid input or usage. Calendars must be converted to UTC in advance. It does not reserve calendar time, place parallel phases, pad runbooks automatically, or model rollback; add a rollback or buffer phase explicitly if the schedule must reserve time for it.
