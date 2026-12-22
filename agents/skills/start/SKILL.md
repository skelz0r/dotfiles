---
name: start
description: Hand a development topic off to a fresh Claude session running in its own worktree and herdr or tmux tab — create the worktree with the project's own setup script, write a self-contained brief from the current conversation, open a herdr or tmux tab with a readable name for the topic and launch dclaude on that brief. Use when the user runs /start, asks to "lance ça dans un worktree", "fais un nouveau tab et worktree", "délègue à une autre session", or wants the topic just discussed to be implemented in parallel.
---

# Start

Counterpart of `/cleanup`: spins up a worktree for a topic and hands it to
a new Claude session in a dedicated tab, or in plan mode (see Plan mode)
a session that only plans until the user validates. Argument: the worktree name
(ticket like `API-7345` or slug like `cnav-nir`), optionally followed by
extra instructions. Without a name, derive a short kebab-case slug from
the topic (2-4 words).

The tab gets its own name: a readable kebab-case slug of the topic
(`omnikles-delegations`, `cnav-nir`), never a bare ticket number, which
says nothing in the tab bar. When the worktree is already named with a
slug, reuse it; when it is a ticket, derive the slug from the topic.

Every project isolates its worktrees differently (ports, Postgres, Redis,
env files), so the setup itself is delegated to the project's script.
This skill only writes the brief and orchestrates the tab.

## Multiplexer

Detect where this session runs, in this order (a multiplexer started
inside the other inherits its variable, so herdr is checked first):

- `HERDR_ENV=1`: herdr. The tab opens in the workspace of the target
  repository, where the user looks for it, not in the caller's: a job
  running in the dotfiles workspace that starts sessions on other
  repositories puts each tab in that repository's workspace. Step 1
  resolves it into `$WS`.
- `$TMUX` set: tmux. The tab is a window of the caller's session.
- neither: no tab can be opened. Run the setup script from this session,
  then hand the user the command to launch the new session themselves
  (`cd <worktree path> && dclaude --brief-file <brief file>`), skip the
  polling of step 5 but still post the inbox item.

## Steps

1. Find the primary checkout and the project's conventions:

   ```bash
   PRIMARY_ROOT="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
   ```

   herdr: find the workspace of that repository, the one whose first
   tab's first pane sits in `$PRIMARY_ROOT` (always the primary
   checkout, never a worktree path, which no workspace has as first
   tab):

   ```bash
   WS="$(herdr-dispatch workspace-for "$PRIMARY_ROOT")" || WS="$HERDR_WORKSPACE_ID"
   ```

   When it fails (exit 2: no workspace for this repository; exit 1:
   herdr unreadable), the tab falls back to the caller's workspace:
   say so in the final report, so the user knows where to look.

   Read the worktree section of `$PRIMARY_ROOT/CLAUDE.md` (or
   `AGENTS.md`, or the `CLAUDE.md` it points to) to learn which script
   creates worktrees and which arguments it takes. Failing that, look
   for it: `ls "$PRIMARY_ROOT"/bin | grep -iE 'worktree.*(setup|add|new)|(setup|add|new).*worktree'`.
   Known examples: `bin/setup_worktree.sh <name> [branch]`,
   `bin/worktree-setup <name> [branch]`.

   Without a setup script, fall back to
   `git worktree add worktrees/<name> -b feature/<name> origin/develop`
   (adapt the base branch) and tell the user nothing else is isolated.

   When the repository uses git-crypt (`git config filter.git-crypt.smudge`
   is set), that fallback fails in the smudge filter: git-crypt looks for
   its key under the worktree's own git dir, not the common dir. Never
   bypass the filter (`-c filter.git-crypt.smudge=cat`): secrets would stay
   encrypted, and syncing or deploying from the worktree would overwrite
   the real ones with ciphertext. Instead, stop if the primary checkout is
   locked (no `$PRIMARY_ROOT/.git/git-crypt/keys/default`); otherwise add
   the worktree with `--no-checkout`, link
   `.git/worktrees/<name>/git-crypt` to `$PRIMARY_ROOT/.git/git-crypt`
   (a symlink, never a copy of the key), then `git -C <worktree> reset -q
   --hard`. Suggest the project gets its own setup script doing this
   (example: `bin/setup_worktree.sh` in freebox-delta-vm).

2. Check the names are free: no existing tab with that name (herdr:
   `herdr tab list --workspace "$WS"`, field `label`;
   tmux: `tmux list-windows -a -F '#{window_name}'`) and no worktree
   already holding a different topic (`git worktree list`). An existing
   worktree for the same topic is fine: setup scripts are idempotent.

   Then bring the default branch up to date, since setup scripts branch
   from it: `git -C "$PRIMARY_ROOT" fetch -q origin`, and fast-forward
   the primary checkout (`git -C "$PRIMARY_ROOT" merge -q --ff-only
   "origin/<default>"`) when it sits clean on the default branch.

3. Write the brief. The new session starts with no context, so the brief
   must stand on its own, in the user's language:
   - a title line `# <title>` (after the slash command line, if any):
     `dclaude` refuses a brief without one and names the session after
     it. Write the topic itself, readable in a session list
     (`Délégations Omnikles : import des mandats`), never a placeholder
     such as `Brief temporaire` or `Brief /start`;
   - the problem and why it matters (the user's report, ticket id);
   - what was already established in this conversation: diagnosis, file
     paths with line numbers, root cause, so it is not redone;
   - the decisions the user made (and the options they rejected);
   - the points left to the new session's judgment, stated as such;
   - constraints from the project's CLAUDE.md that are easy to miss
     (e.g. SDK regeneration, generated files not to edit by hand);
   - for a reused branch only, a first step: fetch and rebase it onto
     `origin/<default>` before any change; a new worktree already starts
     from the up-to-date default branch, and later catch-up rebases
     follow the global CLAUDE.md rule;
   - the cases the user gave to cover, listed as cases to test; no other
     testing instruction, the global CLAUDE.md sets the policy;
   - the expected outcome: atomic commits, PR against the base branch,
     or direct push for internal tooling as the global CLAUDE.md
     allows — unless the user asked for something else;
   - when the project's CLAUDE.md labels pull requests by kind (`bug`,
     `refactor`, `documentation`, `tooling`, `dependencies`,
     `enhancement`…), the label the PR opens with, chosen from the
     topic, and how that CLAUDE.md says to set it: a merge script may
     refuse to merge an unlabelled PR without human review;
   - the inbox item of the topic (step 5): its key, type and title, and
     the instruction to load the `navette-inbox` skill, then, as the
     very first step, repost that key from the new session with the
     same `--type` and `--title` and `--status info`. That repost
     attaches the session link and the pane to the new session (the
     item step 5 posts carries neither), and creates the item if the
     new session gets there first. Then update that key before every
     hand-back, not only at the end: a turn that ends waiting on the
     user, a framing or a `/grilling` recap to validate included, moves
     the item out of `info` first (a Stop hook reminds it once):
     - PR opened, with its two proofs below: `--status waiting
       --template pr --fields -`, `--link` to the PR, a one-line
       description "à relire et merger". `navette template pr` gives the
       fields: `summary` is what the PR does in 2 or 3 sentences,
       `conditions` what must hold before merging, `after_merge` the
       follow-ups besides `/cleanup`. The template's own button merges
       then cleans up, so no merge `--option`: `agentic-review reviewer`
       (`codex-review`, step 8) decides between that button and a review
       to request, offered as `--option` with the review as a condition.
       The session never runs `/cleanup` itself on a pull request: it
       would merge it before the user's review;
     - internal tooling pushed directly: run `/cleanup` right away, which
       archives the item;
     - a pull request the project's `CLAUDE.md` lets the session merge
       itself (an autonomous bugfix or refactoring): once merged, run
       `/cleanup`, never the project's removal script alone nor a
       plain `--status done` post, so the item ends on `--template
       wrap_up` with its `after_merge` points settled. A project
       procedure that stops at the merge does not end the topic:
       SUP-103, SUP-117 and SUP-118 were posted `unread` after
       `bin/local-merge-pr`, never cleaned up, and archived by hand
       without template;
     - blocked on the user: `--status waiting`, what is expected in the
       first line, and still the template of the phase. A PR stays on
       `--template pr`: the blocker goes in `conditions` (what must hold
       before merging) or `decisions` (a choice, with its options), not
       in a free description with `--option` (SKE-326: a merge refused
       by the review gate was posted without template). Design
       decisions to settle before implementing go as `questions` of
       `--template plan`, plan mode or not, never as separate
       `navette ask` (SKE-335, SKE-336);
   - for every pull request, whatever its kind (feature, bugfix,
     cleanup, refactoring), two proofs once the code is finished and
     pushed, before handing back: an agentic review through the
     `codex-review` skill, findings triaged and fixed, its proof of
     review published; then the proof that the change works through
     the `pr-proof` skill, rerun at every later push.
     `codex-review` already sizes its effort to the diff, so a typo
     fix costs little, while a "small" bugfix can touch a mail job or
     an access flow. Without the review the user has to ask for it in
     a second round (a dictation language setting was pushed and
     declared done with no review; four mail bugfixes were briefed
     without one and had to be told afterwards). Only internal
     tooling pushed directly, without a PR, skips it.

   No code, no step-by-step implementation: describe the target, not
   the diff. Save it to the scratchpad directory when one is listed,
   otherwise `mktemp -t start-<name>`. Never inside the repository.

4. Open the tab and launch everything in it, so the user can follow the
   setup output. Starting more than one topic in this run: follow
   Fan-out, whose gate takes the sessions that run CIs. The command to run in it, passed as a single quoted
   argument below:

   ```bash
   <setup script> <name> && cd "$(git worktree list --porcelain | awk '/^worktree /{print $2}' | grep -i '/<name>$')" && dclaude --brief-file <brief file>
   ```

   herdr:

   ```bash
   P=$(herdr tab create --workspace "$WS" --label <tab name> --cwd "$PRIMARY_ROOT" --no-focus | jq -r .result.root_pane.pane_id)
   herdr pane rename "$P" <name>
   herdr pane run "$P" "<command>"
   ```

   tmux:

   ```bash
   W=$(tmux new-window -d -P -F '#{window_id}' -n <tab name> -c "$PRIMARY_ROOT")
   tmux set-option -w -t "$W" @worktree <name>
   tmux send-keys -t "$W" "<command>" Enter
   ```

   The pane label (herdr) or `@worktree` window option (tmux) carries the
   worktree name, so `/cleanup` finds the tab whatever it is called, even
   after a rename.
   The `git worktree list` lookup copes with scripts that lowercase or
   otherwise normalize the name. Always launch Claude with `dclaude`,
   never `claude` directly, and pass the brief with `--brief-file`,
   never as an argument: its text would sit in the command line of the
   processes, where any `pkill -f` on one of its words kills the session.

5. Wait for the session to start, polling the pane until the Claude
   prompt shows up or the setup fails (setup can take several minutes:
   gems, packages, databases):

   ```bash
   herdr pane read "$P" --source recent-unwrapped --lines 25
   tmux capture-pane -p -t "$W" | tail -25
   ```

   On failure, show the error and stop: do not retry blindly. A tab
   queued by `fanout-gate` is done polling (Fan-out).

   Once the session runs, post the topic to the navette inbox (load the
   `navette-inbox` skill), so it is not lost until `/cleanup` archives
   it. The key is the one written in the brief, computed from the real
   worktree path the setup created, since scripts may normalize the
   name; `/cleanup` derives the same key on its own.

   Post it without this session's context: navette reads the session
   link from `CLAUDE_CODE_BRIDGE_SESSION_ID` and the pane where actions
   come back from `HERDR_PANE_ID`, and both would point at this session
   instead of the new one. The new session reposts the key first thing
   (step 3) and takes them over; a post without them never erases them,
   so the order does not matter.

   Post it from inside the new worktree: navette takes the item's
   repository, hence its team, from the `origin` of the current
   directory, and an item never changes team afterwards. Posted from
   the caller's directory, a /start launched by the meeting-watch job
   from `~/dotfiles` filed an apistration topic under team skelz0r and
   repository `skelz0r/dotfiles` for good (SKE-328):

   ```bash
   KEY="worktree:$(basename "$PRIMARY_ROOT"):$(basename "<worktree path>")"
   [[ $KEY == worktree:*:* ]] || { echo "bad key: $KEY"; exit 1; }
   (cd "<worktree path>" && env -u CLAUDE_CODE_BRIDGE_SESSION_ID -u HERDR_PANE_ID \
     navette post --key "$KEY" --type <feature|bugfix|…> --title "<topic>" \
     --description "<one or two lines of the brief>" --status info)
   ```

   Never `--option` on this post: its actions would have no pane to go
   back to.

   Write the key into the brief before launching (step 3): it only
   depends on the worktree name, so derive it from the name the setup
   script will produce, and check it against the real path here. Build
   it with the command above, braces or `$(…)` around every variable,
   and `grep -F` the brief for it before launching: in zsh an unbraced
   `"worktree:$repo:cve-…"` drops `:c` (a history modifier), the
   session then posts under another key and the item of this step
   stays « en cours » forever, out of `/cleanup`'s reach.

## Plan mode

When the caller asks for a plan only (`--plan`, or a scheduled job
such as the meeting triage dispatching actions the user has not
validated yet), the new session plans and never codes until the user
says so. Everything above holds, with these changes.

- Step 4: mark the worktree before launching Claude, so the
  `block-plan-only.sh` hook refuses edits, commits, pushes and posts
  from the very first prompt:

  ```bash
  <setup script> <name> && cd "<worktree lookup>" && plan-only on . && dclaude --brief-file <brief file>
  ```

- Step 3: the brief replaces the expected outcome and the two proofs by
  this plan-mode block, written out in full (the new session has no
  other copy of it):
  - forbidden until the order to implement: editing the repository,
    committing, pushing, opening a pull request, posting on Linear or
    GitHub (comments, issues, statuses). The hook enforces it; reading
    code, running read-only commands and the test suite stay allowed;
  - the plan goes to `~/.local/state/plans/<worktree name>.md`, never
    inside the worktree. One `##` section per field of `navette
    template plan`, under its label and in its order, an empty one
    left out, so each section posts as is into its field. Content of
    the `/plan` command: for a size S or M topic numbered steps naming
    `file:line`, with their risks; for a size L topic a framing
    instead: proposed split into pull requests, open questions, and
    the offer of a `/grilling` round before planning further. Each
    question is `- Q<n>. <question>` followed by 2 to 6 options, the
    recommended one first, or by none when only the user can answer
    it: the inbox then takes a free answer, so never add an « Autre »
    option. Drafts of
    comments or issues the plan calls for are ready to paste;
  - right before posting, check nothing landed meanwhile: `git fetch`,
    `git log --all --since=<date given in the brief>` and `gh pr list
    --search` on the topic, then `git status --porcelain` empty and
    `git rev-list --count origin/<default>..HEAD` at 0. A topic done
    meanwhile is posted `--status unread` with the evidence (SHA, PR)
    and ends with `/cleanup`;
  - post the plan on the item of the topic: `navette post --key <key>
    --status waiting --template plan --fields -`, the JSON on stdin
    (never a file in the worktree), each section of the plan file
    verbatim in its field and each question a `questions` point keyed
    `q<n>`, with the options `Implémenter`, `Poster les brouillons
    seulement`, `Abandonner`. The description is one line: what is
    expected and that the worktree is clean with 0 commit ahead; never
    the plan, whose headings a field covers;
  - on `Implémenter`: `plan-only off .`, implement the steps of the
    plan file, then the normal end of a topic (atomic commits, PR or
    direct push, `codex-review`, `pr-proof`, item updated as in step 3);
  - on `Poster les brouillons seulement`: `plan-only off .`, post the
    drafts as written in the plan, then `/cleanup`;
  - on `Abandonner`: `/cleanup`, which drops the mark with the worktree;
  - a choice on a question, which comes back with the key `q<n>` of
    its point: write it under that question in the plan file, then
    repost the whole `questions` list with that point `"state":
    "done"` (a point left out is withdrawn); when it changes the plan,
    handle it as below;
  - any other text: append it to the plan file as the answer to its
    questions, run `/replan <plan file>` keeping its sections and the
    numbers of its questions, then post the new plan the same way.

## Fan-out

A fan-out is any caller starting more than one topic in the same run:
`--bulk`, an ags job (`AGS_RUN_ID` set) handing an audit, a review or
advisories to several worktrees, a loop over items. A single `/start`
typed by the user is never one and never waits.

The throughput of the machine is set by its cores: fifty sessions
started together finish no sooner than ten, they all crawl, and the
load fails flaky tests that rerun and lengthen the ci-slot queue (on
11/12 a fan-out of ~50 sessions caused 95 % of the week's 182 h of
ci-slot waits). So each session of a fan-out that will run CIs (it
writes code: a feature, a fix, an audit or a review that also fixes
what it finds) goes through
`fanout-gate`: at most 10 active at once (`FANOUT_GATE_LIMIT`, set in
the shell of the tabs), the others wait in their own tab, before
their setup script, and start in launch order as a slot frees up.
A session given a lower limit (`-l 4`) starts only below that many
active ones, however long that takes, and never holds back those
behind it with a higher limit: do not raise a limit to get past it.
`fanout-gate --help` gives when a session stops counting (process
gone, agent idle or blocked 5 min with no ci-slot step under its
own directory, those of nested worktrees left out, 4 h held) and when
it counts again (back at work);
`fanout-gate status` lists the active and waiting ones. Their local
CIs also queue behind the normal ones with `CI_SLOT_PRIORITY=bulk`.

A read-only audit or review never goes through the gate: it uses
little CPU, and queued behind fixes it waits for nothing (on 22/12
audits waited nearly 2 h there). Start it directly with the plain
steps, `CI_SLOT_PRIORITY=bulk` in front of `dclaude`, and write in its
brief that it changes no code and that any heavy step goes through
`ci-slot run`.

Changes to the steps, for the sessions that go through the gate:

- Step 3: save the brief under `~/.local/state/fanout-gate/briefs/`,
  not in the scratchpad: a queued session reads it on admission,
  possibly hours after the caller ended and its scratchpad went.
- Step 4: write the command of step 4 into a launcher beside the
  brief (`~/.local/state/fanout-gate/briefs/start-<name>.sh`), with
  `exec` before `dclaude` and `CI_SLOT_PRIORITY=bulk` in front of it,
  then run the launcher through the gate:

  ```bash
  fanout-gate run -n <name> -- bash <launcher>
  ```

- Step 5: a waiting tab never shows the Claude prompt. Poll until the
  pane shows either the prompt or the `fanout-gate: queued` line, then
  post the item right away; the worktree may not exist yet, so post
  from `$PRIMARY_ROOT` (same `origin`, same team), the key derived
  from the name. A setup failure of a queued session shows later in
  its tab, not to the caller.
- Report: the tabs started and the tabs queued, with
  `fanout-gate status`.

## Report

Tab name and herdr workspace it opened in (flag the fallback to the
caller's workspace), worktree name, path and branch, inbox item URL,
then two or three lines on what the brief asks and which points were
left to the new session's judgment.
