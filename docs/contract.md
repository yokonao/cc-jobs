# App ↔ job script contract (v1)

The app owns **when and how** a job runs. A job script owns **what** it does. They meet only at the interface below: environment variables in, an exit code and an optional output file out, and signals for stopping. Neither side relies on anything else about the other.

## Split of responsibilities

| Concern | Owner |
|---|---|
| Job registry: name, script path, schedule, timeout, enabled, description | App |
| Deciding when to run: schedule, catching up missed runs, pausing through sleep | App |
| At most one run per job at a time | App |
| Stopping a run: timeout, app quit, orphans from a crashed app | App |
| Run history, per-run logs, notifications, UI | App |
| What to check and what to hand off (Claude sessions, prompts, APIs) | Script |
| Deduplication and any other job state | Script, in `$CCJOBS_STATE_DIR` |
| Deciding a precondition is not met (offline, nothing to do) | Script |

The app knows nothing about Claude, prompts or what a job checks. A script knows nothing about schedules, other jobs or the app's files.

## Registry (app side)

`~/.ccjobs/jobs.json`, written by the app's UI and readable as plain text so it can live in git. If it is a symlink (e.g. into a dotfiles repo), the app writes the file it points to and keeps the link. Hand edits are picked up within seconds; if the file stops parsing, the app keeps the last good registry and shows the error.

```json
{
  "version": 1,
  "jobs": [
    {
      "name": "process-kakeibo-inbox",
      "command": "~/.ccjobs/jobs/process-kakeibo-inbox.sh",
      "schedule": { "cron": "0,15,30,45 * * * *" },
      "timeout": "10m",
      "enabled": true,
      "description": "Journal items sent to the kakeibo inbox"
    }
  ]
}
```

- `schedule` is either `{ "cron": "<5-field cron>" }` (weekday 0 = Sunday) or `{ "every": "36h" }`.
- `schedule.skip_dates` (optional, cron only) is a file of dates the job does not run on: one `YYYY-MM-DD` per line, anything after the date is a note, `#` starts a comment. Slots on those dates are not scheduled, so they leave no run in the history. The app rereads the file when it changes.
- `schedule.catchup_within` (optional, e.g. `12h`) drops missed slots instead of catching them up when even the latest one is older than this. The job then waits for its next slot, again leaving no run. Without it, missed slots are caught up however late.
- `timeout` defaults to `30m` and counts awake time only, so a run frozen by sleep keeps its budget after wake.
- `report_within` (optional, e.g. `6h`) is how long a hand-off may wait for its outcome (below) before the app marks it as unreported and notifies. Without it, the app never chases a hand-off.
- `name` is the job's identity: history, state dir and notifications key on it. Renaming a job starts it fresh.
- `title` (optional) is the human-readable name shown in the UI and notifications. Changing it changes nothing else.
- `path` (top level, optional) sets the jobs' `PATH`. `~` is expanded.

## Invocation (app → script)

- `argv` is the command alone, with no arguments. stdin is `/dev/null`.
- The working directory is `$CCJOBS_STATE_DIR`.
- The script runs in its own process group.
- stdout and stderr both go to the run's log. They are for humans: the app never parses them.

Environment:

| Variable | Meaning |
|---|---|
| `CCJOBS_CONTRACT` | Contract version, `1` |
| `CCJOBS_JOB` | Job name |
| `CCJOBS_RUN_ID` | Unique id of this run |
| `CCJOBS_TRIGGER` | `schedule`, `catchup` (first run after missed slots) or `manual` |
| `CCJOBS_STATE_DIR` | Persistent directory for this job only. The app creates it and never touches its contents. |
| `CCJOBS_OUTPUT` | File the script may append structured output to (see below) |
| `PATH` | The registry's `path`, or a default with `~/.local/bin`, mise shims and Homebrew. Not the login shell's. |
| `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG` | As usual. Nothing else from the app's environment is passed on. |

## Result (script → app)

Exit code:

| Code | Meaning | App behaviour |
|---|---|---|
| `0` | Done, including "nothing to do" | Recorded as success |
| `75` (`EX_TEMPFAIL`) | Skipped: a precondition is not met, e.g. offline | Recorded as skipped. No notification, and it does not end a failure streak. |
| anything else | Failed | Recorded as failure and notified |

Optional structured output: one JSON object per line appended to `$CCJOBS_OUTPUT`. The app ignores unknown `type`s and malformed lines, so new types can be added without breaking either side.

```json
{"type": "session", "id": "<claude session id>", "name": "dmarcheck", "handoff": true}
{"type": "summary", "text": "2 new DMARC failures handed off"}
{"type": "noop"}
```

- `session`: the app links the run to that session in the UI. With `"handoff": true`, the run's work goes on in that session, so a person may need to look; the app marks the run as handed off and makes it stand out. Without it, the session only took part. If several lines name sessions, the last one wins, except that a hand-off is not overwritten by a later plain mention.
- `summary`: shown in the run list and in failure notifications instead of the log's last line.
- `noop`: the run succeeded and did nothing, e.g. it checked and found nothing new. The app keeps the run but folds stretches of such runs together, and tells "last checked" apart from "last did something". It only qualifies exit `0`; on any other exit it is ignored. A script that never says `noop` has every successful run shown as having done something.

## Outcome of a hand-off (session → app)

A run that hands off (`"handoff": true` above) ends before its work does. Whoever picks the work up, typically the Claude session, reports how it ended by running:

```sh
ccjobs report <run-id> done      "nothing unusual"
ccjobs report <run-id> attention "3 failed logins from one IP; please look"
```

- `<run-id>` is the handing-off run's `CCJOBS_RUN_ID`. The script passes it on, e.g. in the prompt or message it sends.
- `done`: the work is finished and nobody needs to look. The run shows as completed with the summary.
- `attention`: a person should look. The app notifies and keeps the run in view until a later run of the job takes its place.
- The summary is optional; it replaces the run's own summary in the UI.
- A later report for the same run replaces the earlier one. A report for an unknown run fails with exit `65`.
- Only the job's latest hand-off is chased by `report_within`; an older one without a report is left as it is.

A job that never reports keeps working as before: its hand-offs stay marked as handed off.

## Stopping

On timeout, app quit, or when the app finds a run left by a previous instance, the app sends `SIGTERM` to the script's process group. Ten seconds later it sends `SIGKILL`. A stopped run is recorded as failed.

## What a script must guarantee

- **Safe to rerun.** The app does not retry a failed run; the next scheduled run is the retry. After missed slots it runs once, not once per slot. A script must not assume every slot runs.
- **Safe to stop at any point.** Write state only after the side effect it records has succeeded, and write it atomically (temp file + rename).
- **Self-contained state.** Keep state in `$CCJOBS_STATE_DIR`. Do not read or write another job's state.
- **Runs without the app.** Running the script by hand with the variables above set must behave the same as under the app.

## What the app guarantees

- At most one run of a job at a time. Different jobs may run at the same time.
- The environment above, on every run.
- `$CCJOBS_STATE_DIR` persists across runs, app restarts and app upgrades.
- No run starts while the Mac is asleep, including maintenance DarkWakes, or within 30 seconds after a full wake.

## Internal to the app

Run history (`history.jsonl`), per-run logs and output files under `runs/`, and the app's own log are the app's business. Scripts must not read or write them, and their format can change without a contract change.

## Changing the contract

Additive changes (a new variable, a new output `type`) keep the version. Anything that changes the meaning of an existing item bumps `CCJOBS_CONTRACT`, and the app keeps supporting the previous version until every script has moved.
