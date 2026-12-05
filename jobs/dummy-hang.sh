#!/usr/bin/env bash
# Contract: ignores SIGTERM on purpose, so the app has to escalate to SIGKILL after the grace period.
trap 'echo "got SIGTERM, ignoring it"' TERM
echo "waiting for a response that never comes..."
while true; do sleep 1; done
