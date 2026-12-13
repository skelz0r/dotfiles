# Review prompt template

Codex gets no conversation history. Everything it needs goes in the prompt. Fill each section, drop
the ones that do not apply, write it to a file, pass it to `scripts/codex-review.sh`.

```
Do a code review of <TARGET>. Start with `<GIT COMMAND>` and read the surrounding files.
Review only — do not modify any file.

<ONE LINE ON WHAT THE APP IS>

Domain context you need:
- <INVARIANT OR STATE MACHINE THE DIFF DEPENDS ON>
- <NON-OBVIOUS COUPLING BETWEEN LAYERS>
- <WHAT PRODUCTION DATA ACTUALLY LOOKS LIKE, IF IT MATTERS>

Scale:
<HOW OFTEN THIS CODE RUNS IN PRODUCTION, ITS REALISTIC PEAK, WHAT ONE FAILURE COSTS>
Report only defects reachable at this scale. A race or failure that needs timing or volume this
code never sees is not a finding: mention it in one line at the end, without severity.

What the change claims to do:
<PULL REQUEST DESCRIPTION, VERBATIM>
<LINKED ISSUE (LINEAR OR GITHUB): TITLE, DESCRIPTION, DECISIONS FROM ITS COMMENTS>

Focus, in order of importance:

1. <YOUR OWN STRONGEST SUSPICION, STATED AS A HYPOTHESIS TO CONFIRM OR REFUTE>
2. <SECOND RISK>
3. <BLAST RADIUS: WHAT ELSE CONSUMES THE CHANGED METHOD>
4. <PERFORMANCE, IF A HOT PATH IS TOUCHED>
5. Alignment: does the diff do what the description and the issue above say, and only that? Report
   behaviour the diff changes or assumes without either saying so, and changes unrelated to the
   topic (drive-bys).
   <WHEN THE REPOSITORY MERGES BY LABEL> The pull request is labelled <LABELS>, which lets it merge
   without human review. Check the diff is what the label says: a `refactor` that changes
   behaviour, a `bug` or `documentation` that adds a feature, a `dependencies` that changes code.
6. Error detection: if this breaks in production, does anyone see it before users report it? Report
   errors swallowed, a rescue or fallback that turns a failure into a plausible result, and a
   critical flow touched by the diff that logs nothing, reports nothing to Sentry and raises no
   alert. Say "not applicable" when the diff touches no flow that can fail at runtime.
7. Test quality: would the new specs actually fail against the pre-change code, or are any vacuous?

<ON A LATER PASS ONLY>
Already triaged by earlier passes, do not report them again, whatever their status:
<OUTPUT OF scripts/agentic-review known>

Report concrete defects with file:line and a failing scenario. For each one, name its class (e.g.
"unscoped query on a soft-deleted association") and list every other instance of that class in the
diff, so all of them get fixed at once. Skip style nits. If you find nothing real in a section, say
so plainly instead of inventing findings.

Start each defect with one line of its own, exactly `FINDING: <path>:<line> | <title in one line>`,
then its explanation. Write no such line for anything that is not a defect.
```

## Section notes

**Target.** Prefer a commit range over a working tree: `git show <sha>`, or
`git diff <base>...HEAD`. Name the exact command so Codex does not guess the range.

**Domain context.** The highest-leverage part. Codex reads code well and infers business rules
badly. State the invariant the diff is supposed to preserve, in prose. Example: "status X means the
contact claimed the document is not applicable and the consumer must still arbitrate; it is pending
consumer work even though no file was uploaded."

**Scale.** Mandatory. Without it Codex reviews against an absolute invariant and reports every
theoretical violation, each fix opens a surface the next pass attacks, and the code grows mechanisms
the traffic never needed. On superdocu/app#2302 an INPI client doing a few calls a day, with an
import firing one job per second at peak, got a Redis NX lock then a Lua compare-and-delete
against a process stalled past 30 s behind a 5 s HTTP timeout. "A few calls a day, one job per
second during a CSV import at most, one failure = one extra wrong login" would have kept both out.
Measure the numbers when you can (job counts, request logs) instead of guessing.

**Focus item 1.** Put a real hypothesis here, not a topic. "Check the SQL" wastes the budget.
"The subquery joins the table directly while the association applies `active` and `enabled` scopes —
confirm or refute that a contact on an archived workflow now surfaces a card that renders nothing"
gets a verified yes/no with a repro. If a hypothesis is already disproven, say so and why, so the
budget goes elsewhere.

**Blast radius.** Name the callers by file, especially anything with outward-facing effects
(webhooks, CRM sync, notifications, public API responses). Codex will not find them reliably on its
own and a silent behaviour change there is the expensive kind. Point it at the readers a symbol
search misses: the JSON an endpoint returns, a database column another job or app reads, a feature
flag, a serialized payload, code several calls downstream.

**What the change claims to do.** Codex has no access to GitHub or Linear: paste the pull request
description and the linked issue, comments with decisions included. Without them the alignment item
has nothing to compare the diff with; with no description nor issue yet, write the intent in two
lines and say it comes from you. Triage an undocumented behaviour change as `product` (a human
arbitrates it) and a drive-by as `design`.

**Label.** A repository whose merge script lets some labels (`bug`, `refactor`, `documentation`,
`tooling`, `dependencies`) merge without human review, as its CLAUDE.md or a config such as
`config/merge-protected-paths.yml` says, trusts the label to say what the diff is. Paste the pull
request's labels (`gh pr view --json labels`) and keep the label sentence of item 5. Triage a label
that does not match the diff as `product`, never fixed by relabelling it yourself: `gate` refuses a
`product` finding, so a human decides.

**Error detection.** The other half of the cost of a defect: a bug that raises and pages someone is
cheap, the same bug behind a `rescue => e; nil` ships silently for weeks. Name the critical flow
when you know it (payment, sync, outbound email), so Codex checks its failure path, not the happy
one.

**Already triaged.** On a later pass, the target is the range-diff of the fixes, not the branch, and
this list keeps Codex from re-reporting what was decided: a finding left as intentional or wrong
comes back otherwise, and every repeat costs a round.

**Class of defect.** One instance per pass is how a review drags on for rounds: naming the class
makes the author sweep the diff once.

**FINDING lines.** Keep them verbatim. In thorough mode (`codex-review.sh --runs 3`) the script
reads them to hand each fresh run what the earlier ones reported, and to stop at the first run that
adds nothing; it refuses `--runs` on a prompt without them. Write nothing about the earlier runs
yourself: the script appends that block to runs 2 and 3, with the order to look elsewhere and to
report nothing rather than pad.

**Anti-fabrication clause.** Keep the "nothing real" sentence verbatim. Without it a high-effort run pads the
report with speculative findings to look thorough.

## Sandbox note

The script pins `--sandbox read-only` on purpose. A typical `~/.codex/config.toml` carries
`sandbox_mode = "danger-full-access"` and `approval_policy = "never"`; inherited, that lets a review
rewrite the working tree. Do not drop the flag, and never pass
`--dangerously-bypass-approvals-and-sandbox` for a review.

Codex still runs git and can execute code in memory to build repros — that is what produces verified
findings rather than guesses, and read-only does not prevent it.
