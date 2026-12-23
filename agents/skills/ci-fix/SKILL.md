---
name: ci-fix
description: Drive a red CI back to green — on the default branch of a repository or on one of my pull requests — by reading the failed log, classifying the cause (fault of the branch, flaky, broken on the default branch, infrastructure or third party, CI environment different from the machines), fixing it through /start (direct push for internal tooling, a pull request for client code), re-running and watching until green, with a circuit breaker after two fixes still red. Use when a tab opened by ci-dispatch (ags job ci-watch) says to load ci-fix, when the user says "la CI est rouge", "répare la CI", "fix the CI", "master est rouge", or pastes a red GitHub Actions run.
---

# CI fix

A red CI nobody looks at stays red for days: the dotfiles one did for
about fifteen pushes. This skill takes one red, finds why, and drives it
back to green, or stops and says why it cannot.

Input: the repository, the branch (default branch or pull request), the
red commit, its failing checks and runs, as ci-dispatch writes them in
the prompt; or a run URL or pull request the user gives.

## Two entry cases

- **Dispatched tab** (ci-dispatch prompt, or the user in a main
  checkout): every step below, the fix handed to `/start` (step 4).
- **Session that just pushed** (global post-push rule, `pr-proof`,
  `rebase`, or the work's navette item posted « À toi » by ci-watch):
  already in the worktree of the branch. Skip step 0 and `/start`: fix
  in place, and record the attempts of step 6 on the session's own
  item.

## 0. Inbox item

Load `navette-inbox`. Key `ci:<repo name>:<pr-N or branch>`, type
`bugfix`, title « CI rouge : <repo> <branch or #N> », `--status info`.
Read it first with `navette show` when it exists: its description holds
the fixes already tried on this check (the circuit breaker, step 6).
Link the red run, not the pull request: its own item may track it
(« Posting a blocker », step 3).

## 1. Still red?

```bash
gh run view <run> -R <owner/name> --json status,conclusion,headSha,headBranch,jobs
gh api repos/<owner/name>/commits/<branch>/check-runs --jq '.check_runs[] | [.name, .status, .conclusion] | @tsv'
```

The head moved and is green, or the run was re-run green: nothing to
do, post the item `done` and stop. ci-watch already re-ran the failed
jobs once: a check still red after that re-run is not flaky by default.

## 2. Read the log

```bash
gh run view <run> -R <owner/name> --log-failed | tail -n 200
```

Truncated or without a test summary: `gh run view --job <id> --log`, and
reproduce locally (step 3). Read the job definition
(`.github/workflows/*.yml`) for what the runner installs.

## 3. Classify

Follow the classification of the `rebase` skill (its section 4: does the
job cover code the branch touches, does it pass on the default branch at
that base, does it reproduce locally), then pick one class:

- **Fault of the branch**: a change of the branch broke it.
- **Flaky**: passes and fails on the same commit without change (red,
  re-run green, red again; or green locally ten runs in a row with a
  failure that depends on timing, order or load). Fix the test so it
  waits on state, never with a longer `sleep` (`e2e-tests` skill).
- **Broken on the default branch**: a pull request red for a cause that
  is red on the default branch too. Do not patch it in the pull request:
  fix the default branch (step 4), then rebase the pull request.
- **Infrastructure or third party**: runner, service image, unpinned
  CDN asset, external API, expired secret, GitHub outage. Do not patch
  around it: post it `blocked` (a third party must act) or `waiting`
  (the user must, e.g. renew a secret) as « Posting a blocker » says,
  and stop.
- **CI environment different from the machines**: the code is fine
  where it runs for real, the runner differs (macOS `/bin/bash` 3.2
  instead of the Homebrew bash, a tool version, GNU vs BSD flags, a
  locale, a time zone). Compare versions on both sides. Make the runner
  match the machines when the code only ever runs there (dotfiles);
  make the code portable when it ships elsewhere.

A test that breaks without any intended change of behaviour: say whether
the test or the code is wrong, with the evidence, never adapt the test
silently. A test that only mirrors the implementation: propose deleting
it rather than repairing it.

### Posting a blocker

Whoever must act, and what they must do, comes first. Where it goes
depends on what the cause blocks:

- **The whole repository or account** (billing, quota, runner, outage,
  expired secret), whatever the branch: one item per cause, never one
  per red. GitHub billing once blocked six pull requests of a
  repository in five hours and left six items for a single action. Key
  `ci:<repo name>:infra-<cause>` (`infra-github-billing`), no template,
  first link a red run. Look for it before creating it:

  ```bash
  navette items --json --key-prefix ci:<repo name>:infra- | jq -r '.[] | [.identifier, .key, .status] | @tsv'
  ```

  Not `done`: read it with `navette show` and, if the cause is the
  same, repost its key with this red added to the list in its
  description (a post replaces the description), pull requests as bare
  `#N`. When `waiting`, offer
  `--option "C'est réglé : relance les CI"`: the click re-runs the
  failed jobs of every red listed, then step 5. Then post the item of
  step 0 `done`, its description naming the shared item.
- **This pull request only** (that includes the circuit breaker, step
  6): on the item of step 0, or the session's own. First see which item
  tracks the pull request:

  ```bash
  navette search <pull request URL>
  ```

  - None, or the one you post on: the pull request as first `--link`,
    the run next, and `--template pr` with the blocker as an open
    `conditions` point, key `ci-<check>`: who and what in `text`, the
    evidence in `body`, the run in `url`. Keep the conditions already
    there: a list given is its full state. Repost the point
    `"state": "done"` once they acted.
  - Another item: never link the pull request nor pass it to `--pr`,
    that takes it from its item with its proofs and reviews. No
    template, the run as first link, that item's identifier and `#N` in
    the description. The other item already shows the red CI.
- **The default branch only**: the item of step 0, no template, the run
  as first link.

## 4. Fix

Never in the main checkout of the tab: the fix is a development topic.

- **Pull request**: in a worktree of its branch (`/start` on the
  existing branch), then the `rebase` skill from its section 3 (watch,
  classify, fix with a `codex-review` pass, loop). Rebase only when the
  cause was fixed on the default branch.
- **Default branch, internal tooling** (dotfiles, skills, agent
  configuration, personal scripts, never code shipped to clients):
  `/start` on a branch named `ci-fix/<check>`, so ci-watch sees the work
  and wakes its item instead of opening a second tab. Fix, run the
  project's tests, push directly to the default branch when the
  `pre-push` accepts it, else open a pull request.
- **Default branch, client code**: `/start` on `ci-fix/<check>`, the
  usual flow: pull request, `codex-review`, `pr-proof`.

The /start brief carries the red (run, checks, sha), the class and the
evidence of step 3, the key of the `ci:` item, and says to load ci-fix
for steps 5 and 6. The worktree session reposts that `ci:` item as its
own and keeps the attempts there; this tab ends without posting it.

## 5. Watch until green

After each push or re-run, watch in the background:

```bash
gh run list -R <owner/name> --branch <branch> --commit <sha> --json databaseId,status,conclusion
gh run watch <id> -R <owner/name> --interval 30 --exit-status
```

Green: post the item `done` (`unread` when the cause is worth reading:
an environment gap, a flaky test fixed) and say so. Red again: back to
step 2 on the new run.

## 6. Circuit breaker

Record each fix pushed in the description of the item (« Tentative 1 :
<sha>, <cause supposée> »). After two fixes still red on the same check,
stop: post the item `--status waiting` as « Posting a blocker » (step 3)
says, the condition or else the first line being « 2 corrections encore
rouges sur <check> : à toi de trancher », and the attempts with what the
log says now in the description. Never push a third fix on your own.

## Report

The red (repository, branch, check, run), its class and cause with the
evidence, the fix (commit or pull request), the CI state now, and any
test changed with why the test, not the code, was wrong.
