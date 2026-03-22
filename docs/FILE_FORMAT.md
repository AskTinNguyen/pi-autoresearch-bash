# File format

## `autoresearch.jsonl`

The file is append-only.

### Config header example

```json
{"type":"config","name":"Optimize tests","metricName":"total_ms","metricUnit":"ms","bestDirection":"lower","timestamp":1710000000}
```

### Result example

```json
{"run":1,"commit":"abc1234","metric":1520,"metrics":{"compile_ms":410},"status":"keep","description":"memoize parser cache","timestamp":1710000100,"segment":0,"adapter":"claude-code","hypothesis":"reuse avoids repeated parsing","notes":"small targeted change","wallClockSeconds":5.221,"benchmarkExitCode":0,"benchmarkTimedOut":false,"checksPass":true,"checksTimedOut":false,"checksDuration":1.102,"confidence":null,"failureReason":"improved_primary_metric"}
```

## Status values

- `keep`
- `discard`
- `crash`
- `checks_failed`

## Common failure reasons

- `baseline_established`
- `improved_primary_metric`
- `primary_metric_not_improved`
- `benchmark_failed`
- `benchmark_timeout`
- `checks_failed`
- `checks_timeout`
- `missing_primary_metric`
- `secondary_metric_contract_violation`

## Persistent working files

- `autoresearch.md`
- `autoresearch.sh`
- `autoresearch.checks.sh` (optional)
- `autoresearch.jsonl`
- `autoresearch.ideas.md`

## Control files

These live under `.git/autoresearch/`:

- `loop.lock`
- `loop.stop`
- `runtime.json`

## Repair model

`autoresearch repair` creates a timestamped backup of `autoresearch.jsonl` and truncates the active file from the first malformed line onward.
