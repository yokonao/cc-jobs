#!/usr/bin/env bash
# Builds and installs the app to ~/Applications (a stable path for launchers and the login item), then starts it.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh
osascript -e 'quit app "CCJobs"' 2>/dev/null || true
while pgrep -x CCJobs >/dev/null; do sleep 0.5; done
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/CCJobs.app"
ditto build/CCJobs.app "$HOME/Applications/CCJobs.app"
# The same binary is the `ccjobs report` command that handed-off sessions run.
mkdir -p "$HOME/.local/bin"
ln -sf "$HOME/Applications/CCJobs.app/Contents/MacOS/CCJobs" "$HOME/.local/bin/ccjobs"
open "$HOME/Applications/CCJobs.app"
echo "installed $HOME/Applications/CCJobs.app"
