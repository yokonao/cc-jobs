# ccjobs-app (prototype)

A menu bar app that schedules ccjobs, shows their runs and notifies on failure.

- `~/.ccjobs-proto/jobs.json` holds the schedule: `every` (seconds) or `calendar` (DateComponents keys, like launchd's StartCalendarInterval).
- The app checks every 5 seconds and runs due jobs through `bin/ccjobs-run`, one at a time per job. A missed run (app quit, Mac asleep) runs once when the app is back; after wake it waits 30 seconds for the network.
- `bin/ccjobs-run` appends start and end records to `history.jsonl` and writes one log per run; the app reads them for the menu, the history window and notifications.

## Try it

```
./scripts/build-app.sh   # build/CCJobs.app, ad-hoc signed
./scripts/install.sh     # runner, dummy jobs and jobs.json under ~/.ccjobs-proto
open build/CCJobs.app
```

Clean up by quitting the app and `rm -rf ~/.ccjobs-proto`.

Builds with Command Line Tools alone. They lack the SwiftUIMacros plugin, so the code avoids `@State` and keeps view state in `@Observable` classes.
