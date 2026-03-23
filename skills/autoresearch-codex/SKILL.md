---
name: autoresearch-codex
description: Run pi-autoresearch-bash from a single Codex session without spawning nested codex exec processes. Use when Codex should edit files directly, then call local autoresearch CLI commands to benchmark and log each experiment.
---

# Autoresearch For Codex

Use this when Codex is the active coding agent and should stay in one session.

## Goal

Avoid nested Codex invocation.

Do not wire `autoresearch.adapter.sh` to call `codex exec`.
Instead:
1. Codex edits files directly.
2. Codex runs `autoresearch run-experiment`.
3. Codex inspects the result.
4. Codex runs `autoresearch log-experiment`.
5. Repeat.

## Bootstrap

If the repo is not initialized yet:

```bash
autoresearch setup \
  --name "Optimize <repo>" \
  --objective "<goal>" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command '<benchmark>' \
  --adapter generic
```

If the session files already exist and only the experiment log needs initialization, use:

```bash
autoresearch init-experiment ...
```

## Loop

For each iteration:

1. Make one coherent experiment directly in the working tree.
2. Run:

```bash
autoresearch run-experiment --json
```

3. Read the result:
- `pendingRun.metric`
- `pendingRun.metrics`
- `pendingRun.benchmarkPassed`
- `pendingRun.checksPass`
- `pendingRun.benchmarkOutputTail`
- `pendingRun.checksOutputTail`

4. Record it:

```bash
autoresearch log-experiment \
  --description "short experiment summary" \
  --hypothesis "why this might help" \
  --notes "optional notes"
```

5. Inspect status:

```bash
autoresearch status-experiment
```

## Rules

- Stay in the same Codex session.
- Do not spawn `codex exec` inside adapters.
- Let `log-experiment` decide keep/discard/crash/checks_failed.
- Use `--force-new-metrics` only when a new secondary metric is intentionally becoming part of the contract.
- When checks fail, fix the correctness issue before continuing.
- When the benchmark contract is broken, repair that before continuing.
