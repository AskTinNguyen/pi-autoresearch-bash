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
  - or the generated `autoresearch.adapter.sh` stub / `AUTORESEARCH_GENERIC_ADAPTER_CMD`

## Install

From a checkout of this repo:

```bash
./install.sh
```

That installs the tool into `~/.local/share/pi-autoresearch-bash` and creates an `autoresearch` shim in `~/.local/bin`.

If `~/.local/bin` is not already on your `PATH`, add it first:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## Testing

Run the automated bash suite from the repo root:

```bash
bash tests/run-all.sh
```

The suite uses the generic adapter fixture and disposable git repos under `/tmp`, so it stays deterministic and does not require Claude CLI or Codex CLI.

## Repo structure

```text
install.sh                 # local installer that writes the autoresearch shim
uninstall.sh               # removes the install dir + shim
bin/autoresearch           # main CLI
lib/core.sh                # command router + loop supervisor
lib/config.sh              # path/config resolution
lib/state.sh               # JSONL replay and state reconstruction
lib/runner.sh              # benchmark/checks execution
lib/git.sh                 # commit/revert logic
lib/metrics.sh             # METRIC parsing + confidence math
lib/adapter.sh             # adapter dispatch + prompt construction + retries
lib/adapters/*.sh          # Claude/Codex/generic adapters
skills/autoresearch-codex/ # single-session Codex workflow guidance
templates/*.tpl            # bootstrap templates for new sessions
docs/*.md                  # porting notes + file format
```

## Quick start

Install the tool once, then from the target project you want to optimize:

```bash
autoresearch setup \
  --name "Optimize test runtime" \
  --objective "Reduce end-to-end test runtime without changing coverage" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command 'pnpm test:perf' \
  --adapter generic
```

That creates and configures:

- `autoresearch.md`
- `autoresearch.sh`
- `autoresearch.jsonl`
- `autoresearch.ideas.md`
- `autoresearch.checks.sh` if `--checks-command` is provided
- `autoresearch.adapter.sh` when `--adapter generic` is used
- `autoresearch.config.json` with the default adapter for the repo

Then customize `autoresearch.sh` so it prints at least one metric line:

```text
METRIC total_ms=1234
METRIC compile_ms=410
```

If you used `--adapter generic`, replace `autoresearch.adapter.sh` with a real agent command.
The generated stub already returns valid structured JSON, so you can start the loop immediately and wire the real agent later.

Run one iteration:

```bash
autoresearch run
```

Run the loop:

```bash
autoresearch loop
```

## Codex-managed flow

If Codex is the coding agent, avoid nested `codex exec` inside `autoresearch.adapter.sh`.
Instead, let Codex edit files directly and use the local experiment commands:

```bash
autoresearch init-experiment \
  --name "Optimize test runtime" \
  --objective "Reduce end-to-end test runtime without changing behavior" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command 'pnpm test:perf'

autoresearch run-experiment --json
autoresearch log-experiment \
  --description "memoize parser cache" \
  --hypothesis "avoid repeated parse work"
autoresearch status-experiment
```

`run-experiment` persists the most recent benchmark/checks result under `.git/autoresearch/pending-run.json`.
`log-experiment` consumes that pending result, decides `keep` / `discard` / `crash` / `checks_failed`, then commits or reverts automatically.

Check status:

```bash
autoresearch status
autoresearch status --json
autoresearch watch --seconds 2
```

Override the configured adapter explicitly if you want:

```bash
autoresearch loop --adapter claude-code
autoresearch loop --adapter codex-cli
autoresearch run --adapter generic --force-new-metrics
```

Repair a malformed JSONL log:

```bash
autoresearch repair
```

Stop the loop from another terminal:

```bash
autoresearch stop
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
`autoresearch setup --adapter generic` also writes `autoresearch.adapter.sh` and stores it in `autoresearch.config.json` so `autoresearch run` and `autoresearch loop` work immediately without extra flags.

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
autoresearch setup
autoresearch init
autoresearch init-experiment
autoresearch run
autoresearch run-experiment
autoresearch log-experiment --description "..." --hypothesis "..."
autoresearch loop
autoresearch resume
autoresearch status
autoresearch status --json
autoresearch status-experiment
autoresearch watch
autoresearch repair
autoresearch doctor --adapter claude-code
autoresearch stop
autoresearch clear
autoresearch clear-experiment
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
