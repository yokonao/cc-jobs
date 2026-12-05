#!/usr/bin/env bash
# Copies the runner and dummy jobs to ~/.ccjobs-proto and schedules them with launchd, like the real ccjobs.
set -euo pipefail
cd "$(dirname "$0")/.."

root="$HOME/.ccjobs-proto"
mkdir -p "$root/bin" "$root/jobs"
install -m 755 bin/ccjobs-run "$root/bin/"
install -m 755 jobs/*.sh "$root/jobs/"

for entry in dummy-ok:120 dummy-flaky:60 dummy-slow:180; do
  job=${entry%%:*}
  seconds=${entry#*:}
  label="com.yokonao.ccjobs-proto.$job"
  plist="$HOME/Library/LaunchAgents/$label.plist"
  cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>$root/bin/ccjobs-run</string><string>$job</string></array>
  <key>StartInterval</key><integer>$seconds</integer>
</dict>
</plist>
PLIST
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "loaded $label every ${seconds}s"
done
