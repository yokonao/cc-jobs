#!/usr/bin/env bash
# Removes the prototype launchd agents. ~/.ccjobs-proto is left in place for inspection.
set -euo pipefail
for plist in "$HOME"/Library/LaunchAgents/com.yokonao.ccjobs-proto.*.plist; do
  [[ -e "$plist" ]] || continue
  label=$(basename "$plist" .plist)
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm "$plist"
  echo "removed $label"
done
