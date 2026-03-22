# pi-autoresearch-bash

Bash-first port of [`pi-autoresearch`](https://github.com/davebcn87/pi-autoresearch).

This repo keeps the core ideas of the Pi version:

- append-only `autoresearch.jsonl`
- restart by replaying files, not model memory
- `keep` / `discard` / `crash` / `checks_failed`
- benchmark script separated from correctness checks
- git commit on winners, git revert on losers
- `autoresearch.md` as the human+agent operating manual
- `autoresearch.ideas.md` as the deferred-ideas backlog

It removes Pi-specific UI and hooks and replaces them with a bash supervisor loop plus CLI adapters.

## Status

This is a working local port with the core engine plus parity-focused hardening:

- `init`
- `run`
- `loop` / `resume`
- `status`
- `watch`
- `repair`
- `clear`
- `stop`
- `doctor`
- Claude Code CLI adapter
- Codex CLI adapter
- generic adapter hook
- strict secondary-metric contract checking
- adapter retry on invalid structured output
- richer runtime / lock metadata under `.git/autoresearch/`

## Requirements

- `bash`
- `git`
- `jq`
- one adapter CLI:
  - `claude`
  - `codex`
  - or `AUTORESEARCH_GENERIC_ADAPTER_CMD`

## Testing

Run the automated bash suite from the repo root:

```bash
bash tests/run-all.sh
```

The suite uses the generic adapter fixture and disposable git repos under `/tmp`, so it stays deterministic and does not require Claude CLI or Codex CLI.

## Repo structure

```text
bin/autoresearch           # main CLI
lib/core.sh                # command router + loop supervisor
lib/config.sh              # path/config resolution
lib/state.sh               # JSONL replay and state reconstruction
lib/runner.sh              # benchmark/checks execution
lib/git.sh                 # commit/revert logic
lib/metrics.sh             # METRIC parsing + confidence math
lib/adapter.sh             # adapter dispatch + prompt construction + retries
lib/adapters/*.sh          # Claude/Codex/generic adapters
templates/*.tpl            # bootstrap templates for new sessions
docs/*.md                  # porting notes + file format
```

## Quick start

From the target project you want to optimize:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch init \
  --name "Optimize test runtime" \
  --objective "Reduce end-to-end test runtime without changing coverage" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command 'pnpm test:perf'
```

That creates:

- `autoresearch.md`
- `autoresearch.sh`
- `autoresearch.jsonl`
- `autoresearch.ideas.md`
- `autoresearch.checks.sh` if `--checks-command` is provided

Then customize `autoresearch.sh` so it prints at least one metric line:

```text
METRIC total_ms=1234
METRIC compile_ms=410
```

Run the loop:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch loop --adapter claude-code
# or
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch loop --adapter codex-cli
```

Allow a run to add new secondary metrics intentionally:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch run --adapter codex-cli --force-new-metrics
```

Check status:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch status
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch status --json
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch watch --seconds 2
```

Repair a malformed JSONL log:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch repair
```

Stop the loop from another terminal:

```bash
/Users/tinnguyen/pi-autoresearch-bash/bin/autoresearch stop
```

## Adapter behavior

The bash driver owns:

- loop control
- benchmark execution
- checks execution
- JSONL logging
- keep/discard classification
- git commit / revert
- strict metric contract validation

The adapter owns:

- reading `autoresearch.md`
- making one code change
- returning structured JSON with:
  - `description`
  - `hypothesis`
  - optional `notes`
  - optional `ideas[]`

If an adapter returns invalid JSON or violates schema, the driver retries it automatically with a stricter correction prompt.

### Claude Code CLI

Default command shape:

- `claude --print --output-format json --json-schema ...`
- runs from the target repo
- uses `--dangerously-skip-permissions` because the loop is autonomous

Optional env:

- `AUTORESEARCH_CLAUDE_MODEL`
- `AUTORESEARCH_CLAUDE_PERMISSION_MODE`
- `AUTORESEARCH_CLAUDE_EXTRA_ARGS`
- `AUTORESEARCH_ADAPTER_ATTEMPTS`

### Codex CLI

Default command shape:

- `codex exec --output-schema ... --output-last-message ...`
- runs from the target repo
- uses `--dangerously-bypass-approvals-and-sandbox` because the loop is autonomous

Optional env:

- `AUTORESEARCH_CODEX_MODEL`
- `AUTORESEARCH_CODEX_EXTRA_ARGS`
- `AUTORESEARCH_ADAPTER_ATTEMPTS`

### Generic adapter

Set:

```bash
export AUTORESEARCH_GENERIC_ADAPTER_CMD='my-agent-cli --json'
```

The command receives the prompt on stdin and must print the final JSON object to stdout.

## File protocol

### `autoresearch.md`
Human+agent session brief. This survives restarts and context loss.

### `autoresearch.sh`
Benchmark entrypoint. Must print `METRIC name=value` lines.

### `autoresearch.checks.sh`
Optional correctness gate. Runs only after a passing benchmark.

### `autoresearch.jsonl`
Append-only source of truth for session state.

### `autoresearch.ideas.md`
Deferred opportunities discovered during the loop.

### `.git/autoresearch/loop.lock`
Protects against two loops running at once.

### `.git/autoresearch/runtime.json`
Current phase snapshot for `status` / `watch`.

### `.git/autoresearch/loop.stop`
Safe stop signal consumed at the next loop boundary.

## Command summary

```bash
autoresearch init
autoresearch run --adapter claude-code
autoresearch loop --adapter codex-cli
autoresearch resume --adapter claude-code
autoresearch status
autoresearch status --json
autoresearch watch
autoresearch repair
autoresearch doctor --adapter claude-code
autoresearch stop
autoresearch clear
```

## Design notes

- Baseline is created automatically if the current segment has no runs.
- `keep` commits the current tree.
- `discard`, `crash`, and `checks_failed` revert repo changes while preserving autoresearch files.
- Control files live under `.git/autoresearch/` so `git clean -fd` does not destroy the running loop.
- Confidence score is computed from the current segment using median absolute deviation, mirroring the Pi implementation.
- Existing secondary metrics become part of the benchmark contract. Missing them becomes a fatal infrastructure error. New ones require `--force-new-metrics`.
- Broken JSONL logs can be repaired by truncating from the first malformed line onward while preserving a timestamped backup.

## Remaining gaps vs Pi

- no Pi-style live widget or fullscreen dashboard
- no hook-driven auto-resume after a harness exits unexpectedly
- no backward-compatible replay from Pi session history

## License

MIT
