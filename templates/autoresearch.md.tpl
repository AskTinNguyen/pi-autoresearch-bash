# Autoresearch: __NAME__

## Objective
__OBJECTIVE__

## Metrics
- **Primary**: __METRIC_NAME__ (__METRIC_UNIT_TEXT__, __DIRECTION__ is better)
- **Secondary**: add any important tradeoff metrics that your benchmark emits as `METRIC name=value` lines.

## How to Run
- `./autoresearch.sh` — benchmark entrypoint, should print `METRIC __METRIC_NAME__=<number>`
__CHECKS_LINE__

## Files in Scope
__FILES_IN_SCOPE__

## Off Limits
__OFF_LIMITS__

## Constraints
__CONSTRAINTS__

## Adapter Rules
- The coding agent should make **one coherent experiment per loop**.
- Do not commit or revert manually — the bash driver owns git lifecycle.
- Keep the benchmark honest. Do not shrink fixtures, skip workload paths, or hide work from measurement.
- Update this file when you learn something important.
- Put deferred ideas into `autoresearch.ideas.md`.

## What's Been Tried
- Session initialized.
