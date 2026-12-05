#!/usr/bin/env bash
# Copies the dummy job scripts to ~/.ccjobs-proto/jobs and writes a registry for them unless one exists.
set -euo pipefail
cd "$(dirname "$0")/.."

root="$HOME/.ccjobs-proto"
mkdir -p "$root/jobs"
install -m 755 jobs/*.sh "$root/jobs/"
[[ -e "$root/jobs.json" ]] && { echo "kept existing $root/jobs.json"; exit 0; }
cat >"$root/jobs.json" <<'JSON'
{
  "version": 1,
  "jobs": [
    { "name": "dummy-ok", "command": "~/.ccjobs-proto/jobs/dummy-ok.sh", "schedule": { "cron": "* * * * *" }, "description": "Always succeeds" },
    { "name": "dummy-flaky", "command": "~/.ccjobs-proto/jobs/dummy-flaky.sh", "schedule": { "every": "2m" }, "description": "Fails one run in three" },
    { "name": "dummy-slow", "command": "~/.ccjobs-proto/jobs/dummy-slow.sh", "schedule": { "cron": "*/3 * * * *" }, "description": "Takes 40 seconds" },
    { "name": "dummy-hang", "command": "~/.ccjobs-proto/jobs/dummy-hang.sh", "schedule": { "every": "5m" }, "timeout": "20s", "description": "Never ends and ignores SIGTERM" },
    { "name": "dummy-network", "command": "~/.ccjobs-proto/jobs/dummy-network.sh", "schedule": { "every": "2m" }, "description": "Skips when offline" },
    { "name": "dummy-skip", "command": "~/.ccjobs-proto/jobs/dummy-skip.sh", "schedule": { "every": "2m" }, "description": "Always skips" },
    { "name": "dummy-dedup", "command": "~/.ccjobs-proto/jobs/dummy-dedup.sh", "schedule": { "cron": "* * * * *" }, "description": "Hands off each new item once" }
  ]
}
JSON
echo "wrote $root/jobs.json"
