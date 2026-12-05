#!/usr/bin/env bash
# Contract: state lives in $CCJOBS_STATE_DIR (the working directory), written atomically after the hand-off.
set -euo pipefail
seen=seen.txt
touch "$seen"
item="item-$(( $(date +%M) / 4 ))"  # a new item every 4 minutes
if grep -qxF "$item" "$seen"; then
  echo "$item already handed off"
  exit 0
fi
echo "handing off $item to a session"
session="dummy-$(uuidgen | tr 'A-Z' 'a-z')"
printf '{"type":"session","id":"%s","name":"dedup-demo"}\n' "$session" >>"$CCJOBS_OUTPUT"
printf '{"type":"summary","text":"handed off %s"}\n' "$item" >>"$CCJOBS_OUTPUT"
{ cat "$seen"; echo "$item"; } >"$seen.tmp" && mv "$seen.tmp" "$seen"
