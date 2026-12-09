# Collecting the facts and filling each tab

Everything in the guide is taken from the repository or produced by running
the code. Nothing is estimated or typed from memory.

## The pinned commit

The guide describes one commit: the head of the pushed branch.

```bash
git fetch && git rev-parse HEAD @{u}      # both must match, else push first
gh pr view <n> --json title,url,commits,additions,deletions,changedFiles
```

Put the full hash in `sha`. When the branch moves, bump `sha`, rebuild, and
reread the priorities and the tabs that describe what changed: `build.py` catches a file that
no longer exists or an anchor past the end of a file, not a line that moved
inside a file.

## What can be skimmed

Split the diff between generated, mechanical and hand-written code, with
numbers:

```bash
git diff --numstat <base>...HEAD | awk '{
  g = $3 ~ /^path\/to\/generated\// ? "generated" : $3 ~ /_spec\.rb$|\.test\./ ? "tests" : "code";
  n[g]++; a[g] += $1; d[g] += $2 } END { for (g in n) printf "%-10s %4d files +%d -%d\n", g, n[g], a[g], d[g] }'
```

Generated files are the ones a script writes (a header such as "do not
edit", a CI job regenerating and diffing them). Say which check guarantees
they match the code: that is what lets the reader skip them.

Mechanical changes are the same one-line edit repeated across many files
(a declaration per controller, a renamed constant): show one, count the rest.

## Overview tab

- One sentence in a callout: what changes, for whom, what keeps it true.
- What ships, by surface the user touches (route, screen, command, SDK).
- What can be skimmed, with the numbers above.
- Behaviour changes users will notice, as a Before / After / Why table.

Charts, each only when the PR gives the numbers, all in markdown (syntax in
the docstring of `build.py`):

- **Lines added per zone** (`::: {.chart .stack}`), always: the zones of
  "what can be skimmed", from `git diff --numstat`.
- **Before / after flow** (`::: flows`), when the PR changes a behaviour:
  the paths through the old code and where they end (nothing, twice),
  next to the single path of the new one. Above "what ships", under the
  problem it answers.
- **A value per case, base branch against the PR** (`::: {.chart .bars
  target=…}`), when specs measure something on both: run the PR's new
  specs on the base code (`git checkout <commit of the specs>`, which
  holds the specs and not the fix), read the `got:` of each failure, then
  run them on the branch. Group the cases by what was wrong; the target is
  the expected value.
- **Data a migration touches** (`::: {.chart .stack}`), when it rewrites
  production rows: the count of the migration's `WHERE` turned into a
  `SELECT`, measured read-only on production and dated, against the
  total.

## Flows tab

Only when the diff gives a flow to draw; otherwise no tab, and nothing said
about it. Two diagrams, each when its signal fires:

- **User journey**, when the PR adds or changes a journey across several
  screens, or across channels (web, API, MCP, CLI): what the user does,
  screen by screen, the checks that can refuse it with their error codes,
  what gets stored and where it shows up. Other channels go in a side lane
  converging on the same organizer; a space that must never see the data
  (the end customer's) gets its own box with the specs proving it.
- **System flow**, when several entry points converge on shared logic
  (jobs, organizers, callbacks, webhooks) or a state machine changes: each
  trigger as a box listing the chain of classes it runs, arrows converging
  on the shared step, then its branches, the end state the user sees, and
  the side cases (what does nothing, what deletes). Every branch links the
  spec that proves it.

On superdocu/app#2304 the user could not tell from the prose whether
archiving took the verification proofs along; a system flow where three
triggers converged on `ArchiveValidationProofs`, then split into move and
copy, answered it at a glance.

Draw them in `diagrams.py` (API and example in its docstring), one
function per diagram, referenced from GUIDE.md with
`<!-- diagram: name -->`. Every node names the real class, method or route
and links it with `d.url(path, line)`: the build checks each one at the
pinned commit, which is what keeps a diagram from lying. On the same PR,
the brief said automatic validation went through
`Consumer::ApproveDocumentsGroup`; reading the code to link it showed
`System::ApproveDocumentsGroup`. Check every name in the code before
drawing it, never from a summary. Redraw the diagrams when `sha` moves:
line anchors drift with the code.

Keep each diagram under ~1200 px wide: wider ones scroll inside their
frame on a phone, which is acceptable, but must not widen the page.

## End-to-end tab

Pick one real case that crosses most layers of the change, and follow it
from the code that declares it to what the end user sees. Each step is a
heading saying what the reader is looking at, and a sentence saying how it
differs from the previous step ("what the endpoint can return" is not "what
a caller receives when it happens").

Artefacts, all real:

- **Code**: excerpts copied from the pinned commit, each with its `gh:` link
  on the relevant lines.
- **Payloads**: produced by running the code, never written by hand:
  a serializer called from a console or runner, a request to a local
  server, a fixture replayed. Freeze the clock or the fixture when the
  payload depends on it. Truncate explicitly with `…`. No personal data, no
  token, no internal URL that should not leak.
  When the project has an isolated end-to-end harness (`bin/qa` with a
  throwaway database and fake external APIs), copy it to the scratchpad,
  keep its helpers, replace its main block by the guide's case, and
  save each payload to a file. Between steps, wait for a `go-<step>` file:
  meanwhile the server is up for the browser screenshots of that state.
  Run the copy from the project directory, so its Ruby or Node version
  file applies. Check it dropped its database afterwards.
- **Generated documentation** (OpenAPI, JSON schema, config): the exact
  excerpt of the generated file.
- **Screens**: screenshots of the real application (see below). When the
  case goes through an interface, each step that produces or reads a screen
  shows it right after its request or response, as a small `::: gallery`
  of captioned `::: shot` blocks (the same component as the Design tab):
  the form that sent the payload, the screen built from the response, the
  state after the action. Prefix each caption and alt text with the
  screen's ID from the Design tab (`![E4 · Codes de secours](img/04-backup-codes.png)`).
  When the screenshots come from the UI tests'
  data rather than the run that produced the payloads, say so once at the
  top of the tab.

## Architecture tab

The hand-written code, in reading order: the model, then how it is
assembled, generated, published. One subsection per building block: its
file linked on the method that matters, its role in one sentence, the
contract it relies on. Refactors done on the way get their own short list.

## Specification tab

Generated by `build.py` (`assets/pr_tabs.py`, `assets/spec_tree.rb`): the
RSpec examples of the spec files the PR touches, parsed with Prism at the
base and at the head, without booting the app. An example is keyed by its
chain of `describe`/`context` titles and its own title:

- **new**: only at the head, linked to its line at `sha`;
- **deleted**: only at the base, struck through, linked to its line at the base;
- **changed**: at both, with a different source (body or arguments);
- a renamed title is a deletion plus a new example: no "reworded" status
  until the noise calls for one.

A title that is not a plain string (interpolation, a loop around the `it`,
`it_behaves_like`, an `it { … }` without description) is shown as written
and marked dynamic. A spec file whose diff touches no example (only `let`,
`before`, helpers) is listed with a line saying so. rswag's `path`, verbs and
`response` are groups like `describe`.

The tab ends with the commands to run these specs, generated from the
folder holding `spec/` (`cd siade && bin/rspec …` in a monorepo). When they
need more (an environment variable, a service), write them in the `::: spec`
div: they replace the generated ones. RSpec only for now: a project with
minitest, Jest or XCTest gets no tab until one needs it.

## Commits tab

Generated by `build.py` from `git log --first-parent base..sha`, oldest
first: a bar per commit sized by its added and deleted lines, then a card
per commit with its subject, full message, files (status, renames, +/−,
GitHub link at that commit) and one diff per file, cut past 150 lines with
a link to the rest. Lockfiles, schemas, minified and vendored files are
listed without diff; declare the project's own generated paths in the front
matter (`generated: mocks/payloads/*, clients/*`). A merge commit is shown
without its files.

The only hand-written part is the `::: commits` div: one item per commit
worth pointing at, its short SHA in backticks, then what to look at, linked
like the rest of the guide. `[survol]{.skim}` (`[skim]{.skim}` in English)
badges a commit that can be skimmed (a typo, a regenerated file). The build
warns on a SHA that is not in the range: the branch was rebased.

## Screenshots

The media of the proof comment already reach the guide through the Proofs
tab (`build.py`): capture only what it does not show, such as the screen
of an end-to-end step.

Start from the end-to-end tests the PR touches when the project can
capture them (`bin/qa` with `QA_SCREENSHOTS=1`, see the project's
`verify-<app>` skill, or `create-verify-skill` to set one up): each test
already puts the screen in the state the guide needs, the captures are
reproducible, and driving a browser by hand costs far more. Drive the
app by hand only for a state no test reaches, as below.

```bash
cd <app> && bin/rails s -d                 # or the project's own command
python3 -m http.server 8765               # for static pages: file:// is rejected
agent-browser set viewport 1440 1000
agent-browser open "<url>"
agent-browser eval "JSON.stringify(document.querySelector('#section').getBoundingClientRect())"
agent-browser screenshot --full full.png
python3 -c "from PIL import Image; Image.open('full.png').crop((x, y, x2, y2)).save('img/section.png')"
```

- Crop to the block the text talks about, keep a little context above it.
- Remove development overlays (profiler badges, debug toolbars) by cropping
  or disabling them.
- Restart the application after changing data it memoizes, and reload with
  a query string (`?v=2`) to dodge the browser cache.
- Look at every crop before using it: a screenshot often reveals a bug in
  the change itself (an empty interpolation, a wrong label), fix it first.

## Counting

Every number in the guide comes from a command run on the pinned commit
(`grep -c`, a script over the generated files, `git diff --stat`). When a
number is quoted in several places, check they agree.
