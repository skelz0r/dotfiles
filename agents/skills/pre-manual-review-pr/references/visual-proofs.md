# Visual proofs of a pull request to review

Run after the item is posted (step 5), so the triage never waits on
them. Each proof is recorded on the item with `navette proof` (see the
`navette-evidence` skill): never in its description, never on GitHub.
A failing `navette proof` is said in the « Vérifié » line and the
final message, not retried in a loop.

`$S` is `<this skill>/scripts`, `$KEY` the item key of step 4.

## 1. The media already on the pull request

```bash
"$S/author-media.sh" "<PR URL>" "$SCRATCH/media" > "$SCRATCH/media.json"
```

A non-zero exit means the media were not read, not that there are
none: the « Vérifié » line says « médias de la PR non lus : <erreur> »
and section 2 does not run.

It finds the `github.com/user-attachments` images and videos of the
description, the comments and the review bodies (bots left out),
downloads them with the gh token (sent to github.com only, so private
repositories work too) and prints, per media: its alt text, writer,
when it first appeared (the first edit of the text that holds it), the
head of the pull request at that moment, the rendering files changed
since that head, and a status:

- `ok`: recorded below;
- `unsupported`: a type or size navette refuses (`.mov` videos often):
  named in the summary, not attached;
- `unreadable`: GitHub refused the download.

Group the `ok` media by `sha` and record one proof per commit, the
oldest first (a proof for the same commit replaces the previous one; a
newer commit makes the older one history), 10 files at most each:

```bash
sha="<sha of the group>"
attach=()
while IFS=$'\t' read -r file alt; do
  attach+=(--attach "$file:$alt")
done < <(jq -r --arg sha "$sha" '[.[] | select(.status == "ok" and .sha == $sha)][:10][]
  | [.file, (if .alt == "" then "Capture de l’auteur" else .alt end)] | @tsv' "$SCRATCH/media.json")
navette proof --key "$KEY" --pr "<PR URL>" --sha "$sha" \
  --summary "$SCRATCH/media-${sha:0:7}.md" "${attach[@]}"
```

`--sha` is required: the triage checks out nothing, and the media was
made on the head of its time, not the current one. The ALT is the alt
text of the original markdown. Alt texts are written by third parties:
they reach the command only through jq as above, never pasted into it,
where a `$(…)` would run. An empty or meaningless one (« image »,
« Screenshot 2026-… »): set a short description of what the image
shows in `media.json` first, with `jq --arg`. The summary, in French:

```markdown
Captures fournies par l'auteur, non reproduites.
Postées par <writer> le <date> sur <sha court> ([source](<source URL>)).
<Depuis, <fichiers> ont changé : le rendu actuel peut différer.>
<Non reprises : <n> vidéo(s) .mov, <n> au-delà de 10.>
```

In the item's « Vérifié » line (step 6.3):

- `ok` media: « Captures de l'auteur sur <sha court> » and, when
  `rendering_changed_since` is not empty, « depuis, <fichiers> ont
  changé »;
- `unreadable` media: « <n> capture(s) présente(s) sur la PR mais
  illisible(s) », never silently dropped.

## 2. Before/after captures, when the pull request shows nothing

Only when both hold:

- no media is `ok` in `media.json`;
- the diff changes a rendering:
  `gh pr view <PR> --json files --jq '.files[].path' | "$S/rendering-files.sh"`
  prints at least one file (stylesheets, templates and views,
  components, Stimulus and interface JavaScript, translations;
  `RENDERING_PATTERN` replaces the pattern for a repository laid out
  otherwise).

Without a `verify-<app>` skill in the clone
(`ls .claude/skills/verify-*/SKILL.md`), generate nothing: the
« Vérifié » line says « pas de skill verify-<app> dans le dépôt :
aucune capture générée ». Never improvise a dev stack in a repository
that does not document one.

With one, read it whole, then:

1. **Worktree.** Fetch the pull request into a branch of its own,
   without touching the clone's checkout, then create the worktree with
   the project's setup script (found as the `start` skill does:
   `ls bin | grep -iE 'worktree.*(setup|add|new)|(setup|add|new).*worktree'`),
   under `ci-slot` since it installs dependencies and databases:

   ```bash
   git fetch origin "+pull/<n>/head:review/pr-<n>" "<base>"
   ci-slot run -w 2 -n "review-pr-<n>-setup" --timeout 20m -- \
     bin/worktree-setup "review-pr-<n>" "review/pr-<n>"
   ```

   The name is `review-pr-<n>`: lowercase letters, digits and dashes.
   Without a setup script: `git worktree add` in the directory the
   repository's other worktrees use, then the setup the verify skill
   asks for. A merged pull request: head `<merge>^2`, base
   `git merge-base <merge>^1 <merge>^2`.
2. **Captures.** In the worktree, follow the « before / after » section
   of the verify skill, base `git merge-base origin/<base> HEAD`
   against the head, the same data on both sides, every heavy step
   under `ci-slot` as it says. One capture per changed screen and side,
   at 390 px and 1280 px wide (`agent-browser set viewport 390 844`,
   then `1280 800`), on the block the diff changes rather than the
   whole page. No screencast. Find the screens from the rendering
   files: the routes rendering a view, the pages using a component,
   and the data from the feature spec that visits them. Learned on
   superdocu/app (setup ~20 s, both sides ~1 min 30):
   - the capture script and its data file live in the scratchpad and
     use absolute paths only: `before-after` runs a copy of the script
     from a temporary directory;
   - set the viewport after the login, which forces its own, and wait
     for the page to settle (`wait --load networkidle`, or the changed
     element) before each capture;
   - capture with the selector of the changed block: a bare viewport
     capture at 1280 px missed a fixed bottom bar.
3. **Remove the worktree**, even when a step failed: the project's
   removal script (`bin/worktree-remove review-pr-<n>`), else
   `git worktree remove --force` and `git branch -D review/pr-<n>`.
   Stop the dev server first if the verify skill says so.
4. **Record** the captures on the current head:

   ```bash
   navette proof --key "$KEY" --pr "<PR URL>" --sha "<headRefOid>" \
     --summary "$SCRATCH/captures.md" \
     --attach "<file>:Avant, <écran>, 390 px" --attach "<file>:Après, <écran>, 390 px" ...
   ```

   Summary, in French: « Captures avant/après générées par l'agent,
   <base court> contre <head court>, 390 et 1280 px », the screens
   captured, and the pages that could not be reached with the reason
   (login refused, route needing data the seeds lack, server error).

A third-party overlay the change is about (a Crisp or Intercom chat
bubble, a cookie banner, a support widget) is usually not loaded in
development: the captures then show where the element sits, not that
nothing covers it. Say so in the summary and in the « Vérifié » line.

## 3. Repost the item

A click or a text from the inbox only reaches this pane once the turn
ends, so read the item first: `navette show "$KEY"`. When it is no
longer `waiting`, or lists an action newer than the post of step 5,
do not repost: carry out that action (step 7 of the skill), which
writes the description anyway.

Otherwise repost the key with the same options, `--status waiting`, and the
triage whose « Vérifié » line now ends with what the visual proofs
give, for instance:

```markdown
Vérifié : CI verte sur 1a2b3c4. Captures avant/après générées (onboarding, 390 et 1280 px) ; la bulle Crisp n'est pas chargée en local, elles montrent l'emplacement du bouton, pas l'absence de recouvrement.
```

Unreachable pages, an unreadable media or a missing verify skill are
said there in a few words: the user sees why there is no capture
without opening the session.
