# cc-jobs

Menu bar scheduler for Claude Code background jobs.

A menu bar app that runs ccjobs: it owns the job registry and the schedule, starts each job script, and shows runs, logs and failures. What a job does stays in its script. The two sides meet only at [the contract](docs/contract.md).

## Try it

```
./scripts/install-app.sh   # build, install to ~/Applications and start
```

The app reads `~/.ccjobs`. To try it with dummy jobs instead:

```
./scripts/install.sh       # dummy job scripts and a registry under ~/.ccjobs-proto
defaults write com.yokonao.cc-jobs root ~/.ccjobs-proto
```

Each dummy job exercises one part of the contract: exit 0 (`dummy-ok`), failure with a summary (`dummy-flaky`), skip with exit 75 (`dummy-skip`, `dummy-network`), state and session output (`dummy-dedup`), and the timeout with SIGKILL escalation (`dummy-hang`).

Jobs are added and edited in the app window. `jobs.json` can also be edited by hand.

Go back with `defaults delete com.yokonao.cc-jobs root`. Clean up the dummy jobs with `rm -rf ~/.ccjobs-proto`.

## Notes

- Builds with Command Line Tools alone. They lack the SwiftUIMacros plugin, so the code avoids `@State` and keeps view state in `@Observable` classes.
- `install-app.sh` also links `~/.local/bin/ccjobs` to the app binary, so handed-off sessions can run `ccjobs report` (see docs/contract.md).
- The bundle is ad-hoc signed. Notification permission can end up off without a prompt; the menu warns when it is.
- `scripts/make-icon.swift` draws the icon; `Resources/AppIcon.icns` is built from it.
