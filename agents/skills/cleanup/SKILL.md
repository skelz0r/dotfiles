---
name: cleanup
description: Clean up after a worktree's pull request is merged — check the PR state, then tear the worktree down with the project's own removal script (servers, worktree, local branch, databases), trash the screenshots and screencasts attached to the PR through gh-image, and close its herdr or tmux tab, or at least the session's own pane when it is not the first of its tab. Use when the user runs /cleanup, asks to "nettoie le worktree", "check la PR et nettoie", "la PR est mergée, cleanup", or after confirming a worktree PR was merged. Also lands a PR still open when GitHub allows it: rebases it, resolves the conflicts and merges it before cleaning up, except a feature that had no review or whose latest review still raised findings, unless the user explicitly asks to merge or passes --force.
---

# Cleanup

Tears down a git worktree once its pull request has landed. Argument: the
worktree name (ticket like `API-7345` or slug like `cnav-nir`), a branch
or a PR number. Without argument, use the worktree of the current session.
`--force` skips the review check of step 3 for an open feature PR; it
never bypasses GitHub's own protections.

Every project isolates its worktrees differently (ports, Postgres, Redis,
env files), so the teardown itself is delegated to the project's removal
script. This skill only adds the safety checks around it, the cleanup of the
PR's media and of the tab.

## Steps

1. Find the primary checkout and the project's conventions:

   ```bash
   PRIMARY_ROOT="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
   ```

   Read the worktree section of `$PRIMARY_ROOT/CLAUDE.md` (or
   `AGENTS.md`, or the `CLAUDE.md` it points to) to learn where worktrees
   live and which script removes them. Failing that, look for it:
   `ls "$PRIMARY_ROOT"/bin | grep -iE 'worktree.*(remove|rm)|(remove|rm).*worktree'`.
   Known examples: `bin/remove_worktree.sh <name>`,
   `bin/worktree-remove <name>`.

2. Resolve the PR: `gh pr view <number|branch> --json state,mergedAt,title,body,labels,headRefName,headRefOid,baseRefName,mergeable,mergeStateStatus,reviewDecision,reviews,statusCheckRollup`.
   Map it to its worktree with `git worktree list --porcelain`: the entry
   whose `branch refs/heads/<headRefName>`. This covers both the project
   worktrees directory and Claude Code ones (`.claude/worktrees/`).

3. Land the PR when it is still `OPEN`, then go on with the cleanup.

   A feature is not merged without review: unless the user explicitly
   asked to merge this PR or passed `--force`, stop and report before any rebase when the PR
   is a feature (new behaviour, product change: anything but a bugfix,
   a minor UI change, a refactoring or a technical change without
   product decision) and either:
   - it had no review at all: no GitHub review (`reviews`), no review
     comment, and no review (e.g. Codex) run in this conversation;
   - its latest review still raised several findings that were not all
     addressed by later commits.

   A minor UI change (restyling, moving or resizing existing elements,
   wording, with the same actions and flows) follows the bugfix rule,
   even when it touches the spec: it is an iteration, not a feature.

   The report names what is missing (no review, or the open findings)
   so the user can review, or rerun with `--force` to merge anyway. Bugfixes and
   refactorings follow the project's own rules (some `CLAUDE.md` let the
   session merge them once a review comes back clean).

   - `mergeable` is `CONFLICTING`, or `mergeStateStatus` is `BEHIND`
     (the repository requires up-to-date branches): from the worktree,
     fetch and rebase onto `origin/<baseRefName>`, resolve the conflicts
     by reading both sides (and the commits that introduced them), run
     the tests covering the touched files, then
     `git push --force-with-lease`. Ask the user when a conflict needs a
     functional decision rather than a mechanical merge. A branch merely
     behind its base, without either state, is merged as is: the CI on
     the base branch checks the integration, and a rebase only to catch
     up costs a second full CI run for nothing;
   - after such a push, wait for the checks it triggered
     (`gh pr checks --watch`);
   - merge once `mergeStateStatus` is `CLEAN` (or `UNSTABLE` for
     non-required checks only), with the method the repository uses
     (`git log --merges` on the base branch: merge commits →
     `gh pr merge --merge`, otherwise `--squash` or `--rebase`).

   When the project's `CLAUDE.md` provides local CI scripts, use them
   for both: push with its push script (e.g. `bin/local-ci-push`, whose
   result replaces `gh pr checks`) and merge with its merge script run
   from the worktree (e.g. `bin/local-merge-pr`), never `gh pr merge`,
   which runs the remote CI and may deploy without the local one. A
   merge script running in the background uses the worktree: wait for
   its log (e.g. `tmp/local-ci.log`) to report the end before step 5,
   and report a failed CI or deploy instead of cleaning up. It may leave
   the worktree detached on the merge commit with the branch deleted.

   Stop and report when GitHub blocks the merge (`BLOCKED`: missing
   approval, failing required check, draft) or when the PR is closed
   without merge: never bypass a protection with `--admin`. An unmerged
   worktree holds work that would be lost.

4. Check nothing unpublished remains in the worktree:
   - `git -C <path> status --short` must be empty;
   - `git -C <path> rev-parse HEAD` must equal `headRefOid` (read it
     again after a rebase in step 3), or contain it
     (`git merge-base --is-ancestor <headRefOid> HEAD`) when a local
     merge script left it on the merge commit.
   Otherwise stop and show what would be lost.

5. Freeze the measures of the topic before anything goes:
   `workflow-metrics snapshot <worktree path>` writes its time and
   cost per step to the history kept after the transcripts are purged.
   A failure there never stops the cleanup: mention it in the report.

   From the primary checkout (never from inside the worktree being
   removed), run the removal script with the name it expects (usually the
   worktree directory name). It typically stops the servers, removes the
   worktree, deletes the local branch and drops the worktree's databases.

   If the script keeps the local branch because it looks unmerged (squash
   or merge commit on GitHub, local base branch behind), step 4 already
   proved the branch is published and merged: delete it with
   `git -C "$PRIMARY_ROOT" branch -D <branch>`.

   Without a removal script, follow the manual teardown documented in the
   project's `CLAUDE.md` (servers, simulators, worktree, branch,
   databases). With no such procedure either, fall back to
   `git -C "$PRIMARY_ROOT" worktree remove <path>` then
   `git branch -D <branch>`, and tell the user that servers and databases
   specific to the worktree may be left behind.

6. Look for leftover Postgres databases of the project: those of the
   removed worktree, and those of older worktrees removed by hand.

   ```bash
   psql -d postgres -XAtc "select datname from pg_database where not datistemplate order by 1"
   ```

   Derive the project's naming scheme from `config/database.yml` and the
   worktree setup script (prefix, `DATABASE_SUFFIX`, `-` turned into
   `_`, parallel test suffixes like `_2`…`_16` or `_0`…`_31`). Map every
   suffix to a worktree still listed by `git worktree list` (read each
   worktree's `.env.local` or equivalent for its suffix): the removed
   worktree's databases and those whose suffix matches no worktree are
   orphans. Beware that a branch may use an older naming scheme (read the
   `database.yml` of the worktree itself), and that the primary checkout
   also owns parallel test databases.

   Show the orphans with the worktree they belonged to, drop them with
   `dropdb`, one per line (`while read -r db`: zsh does not word-split
   `for db in $list`). Never drop `*_production` nor backup databases,
   and ask before dropping anything that does not follow the scheme.

7. Trash the screenshots and screencasts the `gh-image` skill attached
   to the PR, now that it is merged and its worktree is gone:

   ```bash
   gh-media-log purge --repo OWNER/REPO --pr <number>
   ```

   It moves each recorded file to the trash (`/usr/bin/trash`, never
   `rm`) and drops its lines from the manifest
   (`~/share/.gh-image-uploads.tsv`); a file already gone only loses its
   line, a file still recorded for another PR or issue is kept. Files
   attached before the manifest existed are not tracked: leave them.
   Never run it when step 3 or 4 stopped the cleanup.

8. Update the topic's item in the navette inbox (load the
   `navette-inbox` skill) before closing any tab, since step 9 may end
   this session. `/start` posted it under a key derived from the
   primary checkout and the worktree directory:

   ```bash
   KEY="worktree:$(basename "$PRIMARY_ROOT"):$(basename <worktree path>)"
   navette post --key "$KEY" --template wrap_up --fields - \
     [--description "<one line no field holds>"] \
     --link "pr|PR #<n>|<PR url>" --status <done|unread|waiting> <<'JSON'
   {"outcome": "<outcome>", "cleaned": ["<what was removed>", "…"],
    "remaining": [{"key": "<stable slug>", "text": "<follow-up not done>",
                  "url": "<its issue, when put off>"}]}
   JSON
   ```

   `navette template wrap_up` gives the fields. `outcome` is `merged`
   for a merged PR or a direct push, `delivered` for work shipped
   without code (a report, an answer, a configuration outside git),
   `closed` for a PR closed unmerged, `abandoned` for a plan abandoned, `duplicate` for a topic
   done meanwhile elsewhere. `cleaned` has one entry per thing
   removed (worktree, branche, bases, médias). `remaining` lists the follow-ups not done, `[]`
   when all is done. A point the user must do themselves keeps the item
   `--status waiting`; a point put off carries the link of its issue or
   ticket in `url`; a remark with nothing to do goes in the
   description. Nothing follows an open point once its item is
   archived: 77 of the 94 left that way from 25 to 28 December 2026 had
   no link (navette#552),
   and `navette post` warns on one (`remaining_untracked`).

   Every worktree ends on this `wrap_up`, with or without a pull
   request: without one, link the commits or the deliverable instead
   of the PR. Merged items ended without any template when no cleanup
   ran (SUP-103, SUP-117, SUP-118: posted `unread` after the merge,
   then archived by hand) or when it stamped `--type cleanup` on a new
   item (SUP-79), template-drift audit SKE-340.

   Before that post, settle the `after_merge` points of the `pr`
   template, which `navette show <item id>` lists under « Après le
   merge »: the `wrap_up` closes them whatever their state, so 36 of
   56 vanished still open on 27 items (SKE-335, SUP-104, DIN-198).
   The conditions of `pr` nobody lifted and the open `findings` of an
   `audit` close the same way: settle them too, each list under its own
   template, with another key in `remaining` when two lists share one.
   Only on an item still on `pr` with such points open: do each one
   you can now, then repost the list once with `--template pr
   --fields -`, with `--status done` on an archived item (without it
   the item reopens as `info`) and no `--status` otherwise (a
   `waiting` reposted ends a snooze): the done ones `"state": "done"` (a
   point « coché par … » counts as done), the others left out, so
   withdrawn, and carried into `remaining` under the same key. Left
   in the list open, they would still count as dropped follow-ups.

   The inbox shows the outcome, what was cleaned, what remains and
   the points of the earlier template in one card: the description
   holds only what no field says (a follow-up done by hand, a
   surprise), and is left out when the fields say it all. « PR mergée
   (9fe3f3c), worktree nettoyé. » under that card repeated it
   (DIN-198).

   Never pass `--type` to an item that exists: the post keeps its kind
   (feature, bugfix…), which the inbox filters and counts on. Stamping
   `cleanup` over it made 350 items of 530 in a month read as cleanups.
   When no item has the key (a worktree older than this convention),
   that post is refused without creating anything (« title est
   obligatoire ; kind n'est pas valide »): post again with
   `--type <kind of the work> --title "<PR title>"`, the kind of the
   work, never `cleanup`.

   The status says whether the user has something left to do, then
   whether they have already seen the work:
   - `waiting` when an open `remaining` point is theirs to do (a
     `sudo`, a login, a setting only they can change), whoever merged:
     say it in the first line of the description, with `--run` when it
     is one command;
   - `done` when the merge came from the user: they merged it
     themselves, ordered it in this session (a message they typed, an
     explicit « merge » or `--force`), or through an order on the item
     (`navette show <item id>` lists them under « Actions demandées »,
     e.g. a click on « Merger »). They saw it, and archiving spares
     them the click that was the inbox's most frequent gesture;
   - `unread` (« À lire ») when the session merged or pushed on its
     own, under the project's rules (an autonomous bugfix or
     refactoring, internal tooling pushed straight to the default
     branch): `done` would hide the item from the inbox's default view
     and the work would end without the user ever seeing it. A `/start`
     brief or a job's prompt is not an order from the user, even when
     it says to push and clean up;
   - `unread` in doubt. Never `info` (« En cours »): the work is
     finished. GitHub's `mergedBy` cannot tell them apart: agents merge
     with the user's own `gh` account.

   Every checkable fact the description states carries a link, never a
   bare claim: the PR, and when the work landed without one (pushed
   straight to the default branch) its commits
   (`--link "link|Commits|https://github.com/<owner>/<repo>/compare/<a>...<b>"`)
   and the CI run announced green (`--link "chart|CI verte|<run URL>"`).
   What is left to do is a `remaining` point, as above, not a closing
   sentence. `navette post` warns on an
   `unread` post without any link (`result_without_link`), not on a
   `done` one: link it all the same. It also warns on a URL of the
   description missing from the links (`url_not_in_links`).

   A question still pending on the item (`navette pending` lists them
   with their item, e.g. « Q625 … item SUP-66 ») wins over both: post
   `unread`, never `done`. The server keeps an item with a pending
   question « À toi » whatever `--status` says, except `done`, which
   would archive it with the question left open, and no agent command
   closes a question, only the user archiving the item does. After a
   merge, such a question is usually moot (the PR went out without its
   answer): open the description with it, e.g. « Q625 sans objet
   depuis le merge : archive l'item, ça la clôt », so the user does not
   read an unexplained « À toi ». On SUP-66 the cleanup said nothing
   and the user asked why a finished item was still waiting.

   When step 3 or 4 stopped the cleanup, post `--status waiting`
   instead, with what blocks (missing review, open findings,
   unpublished commits) in the first line and without `--template`
   nor `--fields`: the item must not look finished while the worktree
   is still there, and it keeps its `pr` template while the pull
   request is open.

9. Always close the tab of the worktree if it exists, whichever way
   step 5 went. Detect the multiplexer like `/start`: herdr when
   `HERDR_ENV=1`, else tmux when `$TMUX` is set, else there is no tab
   to close.

   ```bash
   herdr pane list | jq -r '.result.panes[] | "\(.tab_id) \(.label // "-")"'
   herdr tab list | jq -r '.result.tabs[] | "\(.tab_id) \(.label)"'
   echo "$HERDR_TAB_ID"
   ```

   ```bash
   tmux list-windows -a -F '#{window_id} #{@worktree} #{window_name}'
   tmux display-message -p -t "$TMUX_PANE" '#{window_id}'
   ```

   Without `--workspace`, both lists span every workspace: `/start`
   opens the tab in the workspace of the target repository, which may
   not be the one of the session that cleans up, so never narrow them
   to `$HERDR_WORKSPACE_ID`.

   The tab to close is the one marked with the worktree name by `/start`
   (herdr: a pane labelled with it; tmux: the `@worktree` window
   option); for tabs opened before that, the one named after the
   worktree or after the readable slug of its topic; and the tab Claude
   runs in when this session worked on that worktree, even if its name
   differs. Close it with `herdr tab close <tab_id>` or
   `tmux kill-window -t <window_id>`. If it is the tab Claude runs in,
   report the outcome to the user first, then close it as the very last
   action, since it ends the session. Never close another session's tab
   whose name does not match.

10. When no tab was closed in step 9 (no worktree to clean, or none of
    the tabs matched), still close the pane Claude runs in if it is not
    the first pane of its tab: a session opened in a split next to the
    main one is done once cleanup ran. The first pane is the first entry
    of the layout (herdr) or the lowest pane index (tmux); never close
    it, nor the tab.

    ```bash
    herdr pane layout --pane "$HERDR_PANE_ID" | jq -r '.result.layout.panes[0].pane_id'
    ```

    ```bash
    tmux list-panes -t "$TMUX_PANE" -F '#{pane_index} #{pane_id}' | sort -n | head -1
    ```

    If it differs from `$HERDR_PANE_ID` (or `$TMUX_PANE`), report first,
    then close it as the very last action with
    `herdr pane close "$HERDR_PANE_ID"` or `tmux kill-pane -t "$TMUX_PANE"`.

## Report

One line per step: PR state (and rebase/merge done in step 3), worktree
removed, branch deleted, databases dropped, orphan databases dropped,
media trashed (counts from `gh-media-log`), inbox item posted (its status), tab
or pane closed (or why each one was skipped).
