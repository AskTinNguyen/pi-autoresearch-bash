#!/usr/bin/env bash
set -euo pipefail

# Generic adapter stub.
# Replace this script with a call to your coding agent. The command receives the
# autoresearch prompt on stdin and must print exactly one JSON object on stdout.
#
# Required JSON fields:
#   - description (string)
#   - hypothesis (string)
# Optional JSON fields:
#   - notes (string)
#   - ideas (array of strings)
#
# Example:
#   my-agent-cli --json

cat >/dev/null || true

jq -nc \
  --arg description "bootstrap generic adapter stub" \
  --arg hypothesis "replace autoresearch.adapter.sh with your real agent command" \
  --arg notes "This no-op stub exists so the loop can start immediately. Wire it to your agent when ready." \
  '{
    description: $description,
    hypothesis: $hypothesis,
    notes: $notes,
    ideas: []
  }'
