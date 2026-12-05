#!/usr/bin/env bash
# Contract: exit 75 means skipped (precondition not met); the app records it without notifying.
if ! curl -fsS -m 5 -o /dev/null https://www.gstatic.com/generate_204 2>/dev/null; then
  echo "offline; skipping"
  echo '{"type":"summary","text":"offline"}' >>"$CCJOBS_OUTPUT"
  exit 75
fi
echo "online; would fetch something here"
