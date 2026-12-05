#!/usr/bin/env bash
# Contract: a non-zero exit is a failure; a summary line goes to $CCJOBS_OUTPUT for the notification.
echo "calling a flaky API..."
sleep 3
if ((RANDOM % 3 == 0)); then
  echo "error: upstream returned 503" >&2
  echo '{"type":"summary","text":"upstream returned 503"}' >>"$CCJOBS_OUTPUT"
  exit 1
fi
echo '{"type":"summary","text":"API ok"}' >>"$CCJOBS_OUTPUT"
