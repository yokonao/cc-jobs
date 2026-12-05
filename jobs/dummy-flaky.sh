#!/usr/bin/env bash
echo "calling a flaky API..."
sleep 3
if ((RANDOM % 3 == 0)); then
  echo "error: upstream returned 503" >&2
  exit 1
fi
echo "ok"
