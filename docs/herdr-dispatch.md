# herdr-dispatch contract

`bin/herdr-dispatch` is the single queue of prompts sent to the Claude
sessions of herdr. The dotfiles jobs (ags, ci-dispatch, review-dispatch,
herdr-mains) and the Heraldr iPhone app use it, on the same state
folder, so a send from one never runs at the same time as a send from
the other to the same agent. This page is the contract for callers
outside the dotfiles; `herdr-dispatch --help` lists every option.

## Versions

```
$ herdr-dispatch version
herdr-dispatch 1.3.0
job-format 2
protocol 1
```

One `key value` per line; ignore unknown lines.

- `protocol` changes when a command, its arguments, its output or a
  file of a job folder below change incompatibly. Two copies with the
  same protocol can replace each other.
- `herdr-dispatch` (semver) says which copy is newer. Every commit that
  changes `bin/herdr-dispatch` bumps it, checked by
  `test/herdr-dispatch-version.bats`.
- `job-format` is the highest job format the runner reads. A send is
  written in format 1, a start in format 2: a runner reading less fails
  the job with an "update it" error instead of misreading it.

Heraldr embeds a copy: it runs the Mac's `herdr-dispatch` when its
protocol is the same and its version is greater or equal, else its own
copy. Both run with `/bin/bash`, never `/bin/sh`.

## Commands (protocol 1)

| Command | Stdin | Stdout | Exit |
|---|---|---|---|
| `enqueue --workspace ID [--label LABEL] [--keep-context] [--bytes N]` | prompt | job id | 0, 1 herdr unreadable, 2 refused |
| `enqueue --workspace ID --pane PANE [--keep-context] [--bytes N]` | prompt | job id | same |
| `enqueue --workspace ID [--label LABEL] --start` | not read | job id | same |
| `status` | | TSV, one job per line | 0 |
| `answer JOB_ID` | answer | nothing | 0, 2 refused |
| `read-answer JOB_ID` | | the answer | 0, 2 none |
| `version` | | see above | 0 |

- `{{job_id}}` in a prompt is replaced by the job id.
- `--bytes N` (since 1.2.0) announces the size of the prompt in bytes,
  before `{{job_id}}` is replaced; another size on stdin is refused with
  exit 2 and nothing is queued. A caller sending over a connection needs
  it: `sshd` closes stdin when the connection drops, which reads as the
  end of the prompt, and its first half would go out. Without it the
  prompt is taken as it arrives. Refused with `--start`.
- `--start` queues the start of the -main without prompt: a job of kind
  `start`, behind the jobs already queued for that -main, `sent` once
  the -main runs (started or already there). It sends nothing. Refused
  with `--pane`, `--home-cwd`, `--new-tab` or `--keep-context`.
- `answer` reads a one-line summary, a blank line, then the answer in
  markdown. Refused when the first line is blank, the id does not match
  `^[0-9]{14}-[0-9]+-[0-9a-f]{8}$` or the job is unknown. A second
  answer replaces the first.

### status

Tab-separated, columns in this order; new columns only ever go at the
end:

1. `job_id`
2. `workspace_id`
3. `agent`: a `-main`, a pane id (`w1:p2`) or a tab name
4. `state`: `queued`, `sending`, `sent` or `failed`
5. `error`: why it failed, empty otherwise. Starting with `prompt:` or
   `interrupted while sending`, the prompt may have reached the Claude:
   sending it again may run it twice. Any other error of a new tab came
   before the prompt
6. `answered`: `answered` once `answer` ran, empty otherwise
7. `kind`: `send` or `start`

A queue only advances through its runner, a detached process that dies
with a reboot. `status` restarts, in the background, the runner of
every queue that has a `queued` or `sending` job and no live runner:

- a `queued` job then goes out, even long after its `enqueue`. While
  herdr does not answer, just after a reboot for instance, it stays
  `queued`;
- a job left `sending` turns `failed` with "interrupted while sending:
  Claude may already have received this request, check before sending
  it again". It is never sent again by itself: a request run twice is
  worse than an announced failure. Already answered by then, it turns
  `sent` instead: the answer proves it arrived. An answer handed in
  later is stored, the job stays `failed`.

A Claude that is not ready within a minute of its start fails the job
instead of holding the queue (since 1.3.0), and each job behind it gets
the same minute: `error` names the pane to look at. The trust question
of the home directory, which Claude asks again at every start, is
answered yes; for any other folder it is left to the user.

The change shows in a later `status`. Any `enqueue` to the same agent
restarts its queue the same way, and `start-main` hands over the jobs
queued while it was starting the -main. A send in progress is never
touched: only the holder of the lock of the agent changes its jobs.

## State folder

`$HERDR_DISPATCH_STATE_DIR`, default `~/.local/state/herdr-dispatch`.

- `locks/<agent>/pid`: the runner of that queue. It is abandoned when
  that process is gone, or started after the lock was taken (its pid
  was given to another process, after a reboot for instance).
- `jobs/<job_id>/` holds, as stable files: `agent`, `workspace_id`,
  `label`, `kind`, `state`, `prompt`, `answer` (once answered).
- Retention: a sent job is removed an hour after it was sent, a failed
  one after a day, an answered one a week after its answer. An answer
  to a job already removed is refused as unknown.
- `hooks/answered`: when executable, `answer` runs it after storing the
  answer, with the job id as `$1`, `HERDR_DISPATCH_JOB_DIR` set to the
  job folder and stdin closed. Its output goes to stderr; its failure
  keeps the answer and `answer` still exits 0. Heraldr owns this hook
  (its push notification) and overwrites it.

## Environment

- `HERDR_DISPATCH_DCLAUDE`: the dclaude that starts a missing Claude;
  else the one next to the script, else `dclaude` in `PATH` (`~/.bin`
  added). Without dclaude, a start fails: a bare `claude` would run on
  the wrong account.
