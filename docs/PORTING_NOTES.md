# Porting notes

This repo ports the core of `pi-autoresearch` into a bash-first supervisor.

## Kept from the Pi version

- append-only `autoresearch.jsonl`
- file-based restart and resume
- `autoresearch.md` as operating brief
- `autoresearch.ideas.md` as deferred idea backlog
- benchmark/checks split
- `keep` / `discard` / `crash` / `checks_failed`
- git commit on keep, git revert on non-keep
- per-segment configuration headers in JSONL
- confidence score based on MAD

## Replaced from the Pi version

- Pi extension tools -> bash CLI commands
- `/autoresearch` command -> `autoresearch <subcommand>`
- widget/dashboard -> `status`, `status --json`, and `watch`
- session hooks -> lock file + loop supervisor
- prompt injection -> adapter-generated prompt per iteration

## Hardening added after the first port

- strict secondary metric contract validation
- richer failure reasons stored in JSONL
- repair command for malformed JSONL logs
- runtime metadata under `.git/autoresearch/runtime.json`
- lock metadata under `.git/autoresearch/loop.lock`
- adapter retry on invalid structured output
- richer adapter prompts and harness-specific extra args
