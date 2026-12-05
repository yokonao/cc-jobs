#!/usr/bin/env bash
# Copies the runner, dummy jobs and jobs.json to ~/.ccjobs-proto. The app itself schedules them.
set -euo pipefail
cd "$(dirname "$0")/.."

root="$HOME/.ccjobs-proto"
mkdir -p "$root/bin" "$root/jobs"
install -m 755 bin/ccjobs-run "$root/bin/"
install -m 755 jobs/*.sh "$root/jobs/"
[[ -e "$root/jobs.json" ]] || install -m 644 jobs/jobs.json "$root/jobs.json"
echo "installed to $root"
