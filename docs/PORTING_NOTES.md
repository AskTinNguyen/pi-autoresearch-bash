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
- widget/dashboard -> text `status`
- session hooks -> lock file + loop supervisor
- prompt injection -> adapter-generated prompt per iteration

## New bash-specific decisions

- loop control files live under `.git/autoresearch/`
- adapters are explicit modules
- classification is driver-owned instead of model-owned
- baseline runs are automatic when a segment has no experiments yet
