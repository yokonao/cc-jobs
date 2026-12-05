# ccjobs-app (prototype)

A menu bar app that runs ccjobs: it owns the job registry and the schedule, starts each job script, and shows runs, logs and failures. What a job does stays in its script. The two sides meet only at [the contract](docs/contract.md).

## Try it

```
./scripts/install.sh       # dummy job scripts and a registry under ~/.ccjobs-proto
./scripts/install-app.sh   # build, install to ~/Applications and start
```

Each dummy job exercises one part of the contract: exit 0 (`dummy-ok`), failure with a summary (`dummy-flaky`), skip with exit 75 (`dummy-skip`, `dummy-network`), state and session output (`dummy-dedup`), and the timeout with SIGKILL escalation (`dummy-hang`).

Jobs are added and edited in the app window. `jobs.json` can also be edited by hand.

Clean up by quitting the app, deleting `~/Applications/CCJobs.app`, and `rm -rf ~/.ccjobs-proto`.

## Notes

- Builds with Command Line Tools alone. They lack the SwiftUIMacros plugin, so the code avoids `@State` and keeps view state in `@Observable` classes.
- The bundle is ad-hoc signed. Notification permission can end up off without a prompt; the menu warns when it is.
- `scripts/make-icon.swift` draws the icon; `Resources/AppIcon.icns` is built from it.
