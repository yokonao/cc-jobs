# ccjobs-app (prototype)

A menu bar app that shows ccjobs runs and notifies on failure. Scheduling stays with launchd; `bin/ccjobs-run` appends a start and an end record per run to `~/.ccjobs-proto/history.jsonl`, and the app tails that file.

## Try it

```
./scripts/build-app.sh        # build/CCJobs.app, ad-hoc signed
./scripts/install-agents.sh   # dummy jobs under ~/.ccjobs-proto, scheduled by launchd
open build/CCJobs.app
```

`dummy-flaky` fails about one run in three, so failure and recovery notifications show up within a few minutes.

Clean up with `./scripts/uninstall-agents.sh` and `rm -rf ~/.ccjobs-proto`.

Builds with Command Line Tools alone. They lack the SwiftUIMacros plugin, so the code avoids `@State` and keeps view state in `@Observable` classes.
