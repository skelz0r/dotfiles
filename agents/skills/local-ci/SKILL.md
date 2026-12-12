---
name: local-ci
description: Build or change a project's local CI (bin/local-ci and its push, hook and durations scripts) from the lessons four projects paid for - one entry point also run by GitHub, timeouts through ci-slot with the slot wait left out, a durations history whose header only widens, skips keyed on content rather than paths, a Local CI commit status set before GitHub stops polling. Use when adding a local CI to a project, adding or changing a step, a timeout, a skip, a durations history or a Local CI status, when the user says "ajoute une CI locale", "bin/local-ci", "la CI locale est lente", "la CI locale a bloqué", "test-durations", or before copying another project's local CI script.
---

# Local CI

Each project keeps its own `bin/local-ci`: its steps, order and skips
are its own, and navette and superdocu_app also run it on GitHub
Actions, where `~/dotfiles` does not exist. What is shared is the
machine, through `ci-slot`, and the lessons below. Do not extract a
common library or copy a script wholesale: the four existing scripts
(navette, heraldr, local_events, superdocu_app) share almost no line,
and every copy diverged from its first commit.

Before writing a mechanism listed here, read how the cited project did
it and reuse the idea, not the file.

## One entry point

- `bin/local-ci` is the single list of checks. A push script, a hook
  and GitHub Actions all call it, so a check added once runs everywhere
  (navette `660cb090`, superdocu_app `9555374b3`).
- Every step and wrapper takes `--help` and refuses unknown arguments
  (superdocu_app `d0a1584be`).

## Sharing the machine

- Every heavy step runs through `ci-slot run -w <cores> -n "<project>
  <worktree> <step>"`, never bare. Without `ci-slot` (GitHub, a
  teammate's machine) it runs bare; outside `CI`, warn that nothing
  limits concurrent runs (superdocu_app `d5397ec00`).
- Under `CI_SLOT_HELD` (the whole `bin/local-ci` started under
  `ci-slot run`), inner steps run without waiting again: `ci-slot`
  already does it.
- `bin/local-ci` never sets a priority itself: its steps inherit
  `CI_SLOT_PRIORITY` from the caller. Only a script whose status
  gates a deploy (the merge commit's run of `bin/local-merge-pr`)
  sets `CI_SLOT_PRIORITY=merge` around its `bin/local-ci` call.

## Test reports

`ci-slot` only kept exit codes, so a red step could not say how many
tests failed nor which, and unstable tests stayed invisible: 122 of
134 navette end-to-end failures passed again on the same commit,
found only by reading navette's own TSV by hand. So every step that
runs tests also writes a JUnit XML report into `CI_SLOT_REPORT_DIR`
when it is set, with the tool's standard reporter, next to its usual
output; `ci-slot` records the counts and the failed tests, and
`workflow-metrics flaky` lists the unstable ones per project.

- Write only when the variable is set: on GitHub or without
  `ci-slot` the step behaves exactly as before.
- Never parse the tool's output, never a home-made format: only the
  JUnit XML counts.
- The contract and the command per tool: `ci-slot --help` and
  `ci-slot help report`. Pass `--inputs-hash` when the step can hash
  what it reads, so runs of a dirty worktree compare too.

## Timeouts

Every step is bounded. A step without one is how an iOS unit run held
8 cores for 86 min at 0% CPU, and how a local CI push hung 1h06 on
xcodebuild (local_events `a74d2144`).

- Inside `ci-slot`, pass `--timeout`: it leaves the slot wait out,
  sends TERM to the whole process group, KILL after a grace period,
  and exits 124 naming the step. Fast steps declare a tight one
  (lint, unit tests: `2m`). Do not reimplement the wait subtraction:
  local_events, superdocu_app and navette each did it by hand before
  `ci-slot` could.
- Without `ci-slot`, keep a fallback with the same contract: the step
  in its own process group, TERM then KILL, exit 124 reported as a
  failure titled "timed out", so it reads apart from a red test
  (superdocu_app `c1776aa86`).
- On GitHub Actions, the job's `timeout-minutes` is enough.
- The slot wait still belongs in the durations history, in its own
  column: use `--wait-file` to read it (superdocu_app `7dc449fa7`).

## Durations history

A suite that slows a little with every branch goes unnoticed until the
CI feels slow (local_events `5fefc103`, navette `cd5fff9a`).

- One TSV in the primary checkout (`git rev-parse --git-common-dir`),
  shared by every worktree, one row per run: steps, wall time, slot
  wait, load, mode (parallel or sequential), full or partial, status
  and failed step. Record failed runs too (local_events `800cd3f3`).
- The header only widens. Old worktrees still run the old script:
  a writer that rewrites the header to its own columns drops the
  others. This bug was fixed twice (local_events `3b85424f`, navette
  `c1fb845e`). Append new columns last, keep unknown ones, and take
  step columns from the steps the run passes, not from a list in the
  recorder.
- Compare only quiet full runs (load per core below a threshold)
  against the median of the last 10; warn, never fail.
- Recording never blocks the run: bound it and print a warning when
  it fails.

## Skips

Skip on what the change is, not on which paths it touches.

- A green full run on a clean checkout records its tree; a later run
  on the same tree (reworded commit, merge commit of an up-to-date
  branch) reuses the result (superdocu_app `514313f9a`, navette
  `c48e9e31`).
- A costly suite (iOS) keys its cache on the patch-id of the branch's
  diff on the surface it sees, since its merge-base: a clean rebase
  keeps it (local_events `040abb19`). A docs-only skip that requires
  the whole branch to be documentation almost never fires
  (local_events `4da916b6`).

## Local CI status on GitHub

- Push, then set `Local CI` to `pending` as soon as the commit exists on
  GitHub, before anything slow: a remote workflow that polls for it
  gives up otherwise and runs the whole suite (superdocu_app
  `91db6bce5`).
- Set it on failure too, with the failed step: without a remote CI it
  is the only signal on the PR (heraldr `6d11156`, superdocu_app
  `1e406d85a`).
- Only from a clean worktree, never on the default branch, with a lease
  on the remote revision read beforehand.

## Parallel steps

Run steps in parallel only when they share no state (database, port,
build output), each in its own slot and log file, the first failure
stopping the others (navette `7575f64c`). A step that needs another's
output waits for it explicitly.
