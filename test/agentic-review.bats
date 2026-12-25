#!/usr/bin/env bats

load helpers

AGENTIC_REVIEW="$REPO_ROOT/agents/skills/codex-review/scripts/agentic-review"

setup() {
  local git_bin
  git_bin="$(command -v git)"
  setup_sandbox
  export PATH="$PATH:$(dirname "$git_bin")"
  export GIT_AUTHOR_NAME=me GIT_AUTHOR_EMAIL=me@example.com
  export GIT_COMMITTER_NAME=me GIT_COMMITTER_EMAIL=me@example.com
  export MOCK_AUTHOR=me
  export MOCK_COMMENTS=""
  stub gh 'case "$*" in
  "pr view --json"*)
    printf "{\"number\":12,\"url\":\"https://github.com/acme/app/pull/12\",\"author\":{\"login\":\"%s\"},\"headRefOid\":\"%s\",\"baseRefName\":\"main\",\"state\":\"OPEN\"}\n" "$MOCK_AUTHOR" "$(git rev-parse HEAD)" ;;
  "api user"*) echo me ;;
  "api --paginate"*) printf "%s" "$MOCK_COMMENTS" ;;
  "api -X PATCH"*) cat > "$STUB_DIR/comment.md"; echo "https://github.com/acme/app/pull/12#issuecomment-101" ;;
  "api repos/acme/app/issues/12/comments -F"*) cat > "$STUB_DIR/comment.md"; printf "101\thttps://github.com/acme/app/pull/12#issuecomment-101\n" ;;
  "issue list"*) printf "%s" "${MOCK_ISSUES:-[]}" ;;
  "issue create"*) cat > "$STUB_DIR/issue.md"; echo "https://github.com/acme/app/issues/77" ;;
  *) cat > /dev/null ;;
esac'
  stub linear 'echo "linear must not be reached from the tests" >&2; exit 1'
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO"
  cd "$REPO"
  git init -q -b main
  seq 1 30 > a.txt
  seq 1 30 > b.txt
  git add . && git commit -qm init
  git switch -qc feature
  sed -i.bak 's/^5$/five/' a.txt && rm a.txt.bak
  git commit -qam "Spell five"
}

agentic_review() {
  case "$1" in
    start|publish|check|show|risk|gate) "$AGENTIC_REVIEW" "$@" --base main ;;
    *) "$AGENTIC_REVIEW" "$@" ;;
  esac
}

status_calls() {
  stub_calls gh | grep "statuses/" || true
}

write_calls() {
  stub_calls gh | grep -e "statuses/" -e "PATCH" -e "body=" || true
}

review_branch() {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --title "five is wrong" --left "by design" --verdict intentional > /dev/null
}

@test "nothing is posted on a pull request opened by someone else" {
  review_branch
  export MOCK_AUTHOR=someone-else

  run agentic_review publish
  assert_equal "$status" 2
  assert_contains "$output" "someone else's pull request"
  assert_equal "$(write_calls)" ""
}

base_on_github() {
  export MOCK_BASE_TIP="$1"
  stub gh 'case "$*" in
  "pr view --json"*)
    printf "{\"number\":12,\"url\":\"https://github.com/acme/app/pull/12\",\"author\":{\"login\":\"me\"},\"headRefOid\":\"%s\",\"baseRefName\":\"main\",\"state\":\"OPEN\"}\n" "$(git rev-parse HEAD)" ;;
  "api repos/acme/app/git/ref/heads/main"*) [ -n "$MOCK_BASE_TIP" ] || exit 1; echo "$MOCK_BASE_TIP" ;;
  "api user"*) echo me ;;
  *) cat > /dev/null ;;
esac'
}

base_moves_on_origin() {
  git clone -q --bare . "$BATS_TEST_TMPDIR/origin.git"
  git remote add origin "$BATS_TEST_TMPDIR/origin.git"
  git fetch -q origin
  git switch -q main
  sed -i.bak 's/^25$/twenty-five/' b.txt && rm b.txt.bak
  git commit -qam "Spell twenty-five"
  NEW_TIP="$(git rev-parse HEAD)"
  git push -q "$BATS_TEST_TMPDIR/origin.git" main
  git reset -q --hard HEAD~1
  git switch -q feature
}

@test "a base that moved on GitHub is fetched before the diff is read" {
  base_moves_on_origin
  base_on_github "$NEW_TIP"

  "$AGENTIC_REVIEW" start --reviewer Codex --scope "whole branch" > /dev/null
  assert_equal "$(git rev-parse origin/main)" "$NEW_TIP"
}

@test "a base already at GitHub's tip is not fetched again" {
  base_moves_on_origin
  base_on_github "$(git rev-parse origin/main)"

  "$AGENTIC_REVIEW" start --reviewer Codex --scope "whole branch" > /dev/null
  assert_equal "$(git rev-parse main)" "$(git rev-parse origin/main)"
}

@test "a base GitHub does not answer for is fetched too" {
  base_moves_on_origin
  base_on_github ""

  "$AGENTIC_REVIEW" start --reviewer Codex --scope "whole branch" > /dev/null
  assert_equal "$(git rev-parse origin/main)" "$NEW_TIP"
}

@test "a dry run posts nothing" {
  review_branch

  run agentic_review publish --dry-run
  assert_equal "$status" 0
  assert_contains "$output" "status success"
  assert_equal "$(write_calls)" ""
}

@test "the human reviewer is requested only after the review is posted" {
  review_branch

  run agentic_review publish --request-reviewer un3x --request-reviewer alice
  assert_equal "$status" 0
  assert_contains "$output" "review requested from un3x, alice"
  assert_contains "$(stub_calls gh | tail -n 1)" "pulls/12/requested_reviewers -f reviewers[]=un3x -f reviewers[]=alice"
}

@test "a dry run requests no reviewer" {
  review_branch

  run agentic_review publish --dry-run --request-reviewer un3x
  assert_contains "$output" "[dry-run] request a review from un3x"
  assert_equal "$(stub_calls gh | grep requested_reviewers || true)" ""
}

@test "the branch reviewed as is is covered, with the findings in the status" {
  review_branch

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=success"
  assert_contains "$(status_calls)" "context=Agentic review"
  assert_contains "$(status_calls)" "description=Codex xhigh x1: 0 fixed, 1 not fixed"
  assert_contains "$(status_calls)" "target_url=https://github.com/acme/app/pull/12#issuecomment-101"
}

@test "a rebase without conflict on a newer base keeps the branch covered" {
  review_branch
  git switch -q main
  sed -i.bak 's/^25$/twenty-five/' b.txt && rm b.txt.bak
  git commit -qam "Unrelated change on main"
  git switch -q feature
  git rebase -q main

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=success"
}

@test "code committed after the last pass leaves a pass due, without blocking" {
  review_branch
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=pending"
  assert_contains "$(status_calls)" "description=Stale: 1 file unreviewed, a pass is due."
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| Not reviewed |"
}

review_guarded_grant() {
  printf 'def promote(user):\n    if user.admin:\n        audit(user)\n        grant(user)\n' > roles.py
  git add roles.py && git commit -qm "Add promote"
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
}

move_grant_out_of_the_guard() {
  printf 'def promote(user):\n    if user.admin:\n        audit(user)\n    grant(user)\n' > roles.py
  git commit -qam "Dedent"
}

record_as_before_whitespace_counted() {
  python3 - "$(git rev-parse --absolute-git-dir)/agentic-review/feature.json" "$@" << 'PYTHON'
import hashlib, json, subprocess, sys
path, *overrides = sys.argv[1:]
state = json.load(open(path))
review = state["passes"][-1]
del review["fingerprint"]
for name in review["files"]:
    diff = subprocess.run(["git", "diff", review["base"], review["head"], "--", name], capture_output=True).stdout
    review["files"][name] = subprocess.run(["git", "patch-id", "--stable"], input=diff, capture_output=True).stdout.decode()[:12]
if "risk" in state:
    state["risk"]["digest"] = hashlib.sha1(json.dumps(review["files"], sort_keys=True).encode()).hexdigest()[:16]
review.update(override.split("=", 1) for override in overrides)
json.dump(state, open(path, "w"))
PYTHON
}

@test "an indentation changed after the last pass leaves a pass due and keeps an agent from merging" {
  review_guarded_grant
  move_grant_out_of_the_guard

  run agentic_review gate
  assert_equal "$status" 1
  assert_not_contains "$output" "can be merged without a human"

  run agentic_review publish
  assert_contains "$(status_calls)" "state=pending"
  assert_contains "$(status_calls)" "description=Stale: 1 file unreviewed, a pass is due."
}

@test "line endings changed after the last pass leave a pass due" {
  printf '#!/bin/sh\necho ok\n' > run.sh
  git add run.sh && git commit -qm "Add run"
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  printf '#!/bin/sh\r\necho ok\r\n' > run.sh
  git commit -qam "Change line endings"

  run agentic_review publish
  assert_contains "$(status_calls)" "state=pending"
}

@test "a pass recorded when whitespace was ignored still covers the code it read, with its merge risk" {
  review_guarded_grant
  agentic_review risk > /dev/null
  record_as_before_whitespace_counted

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=success"
  assert_not_contains "$(cat "$STUB_DIR/comment.md")" "before the last changes"
}

@test "a pass recorded when whitespace was ignored does not cover an indentation changed since" {
  review_guarded_grant
  record_as_before_whitespace_counted
  move_grant_out_of_the_guard

  run agentic_review publish
  assert_contains "$(status_calls)" "state=pending"
}

@test "a pass recorded when whitespace was ignored is due again once its commits are gone" {
  review_guarded_grant
  record_as_before_whitespace_counted head=0123456789012345678901234567890123456789

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=pending"
}

@test "a confirmation pass on the fixes covers the branch again" {
  review_branch
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"
  agentic_review start --reviewer Codex --effort medium --scope "fixes of Codex 1" > /dev/null

  run agentic_review publish
  assert_contains "$(status_calls)" "state=success"
  assert_contains "$(status_calls)" "description=Codex xhigh x1, Codex medium x1"
}

@test "the fresh runs of a thorough first pass count as one pass, for the status and the gate" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review runs 3 > /dev/null
  agentic_review finding --run 1 --kind bug --title "five is wrong" --fixed "spelled out" > /dev/null
  agentic_review finding --run 3 --kind bug --title "six is wrong" --fixed "spelled out" > /dev/null
  agentic_review publish > /dev/null

  assert_contains "$(status_calls)" "description=Codex xhigh x1: 2 fixed"
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| Codex, xhigh, 3 runs |"
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| Codex 1, run 3 | six is wrong |"
  run agentic_review gate
  assert_not_contains "$output" "raised after the first pass"
}

@test "a UX review recorded after the fixes leaves the code pass due" {
  review_branch
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"
  agentic_review start --reviewer "Claude ux-review" --advisory --scope "UX: 12 findings, 3 Important" > /dev/null

  run agentic_review publish
  assert_contains "$(status_calls)" "state=pending"
  assert_contains "$(status_calls)" "description=Stale: 1 file unreviewed, a pass is due. Codex xhigh x1:"
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| Claude ux-review | "
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| UX: 12 findings, 3 Important |  |  |"
}

@test "a finding recorded after a UX review goes to the code pass" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review start --reviewer "Claude ux-review" --advisory --scope "UX" > /dev/null
  agentic_review finding --kind bug --title "five is wrong" --left "by design" --verdict intentional > /dev/null

  run agentic_review show --json
  assert_contains "$output" '"pass": "p1"'
}

@test "an existing review comment is edited instead of adding a second one" {
  review_branch
  export MOCK_COMMENTS=$'101\thttps://github.com/acme/app/pull/12#issuecomment-101\n'

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(stub_calls gh)" "api -X PATCH repos/acme/app/issues/comments/101"
  assert_not_contains "$(stub_calls gh)" "api repos/acme/app/issues/12/comments -F"
}

@test "going from covered to stale posts no notice" {
  review_branch
  agentic_review publish > /dev/null
  export MOCK_COMMENTS=$'101\thttps://github.com/acme/app/pull/12#issuecomment-101\n'
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"

  agentic_review publish > /dev/null
  assert_equal "$(stub_calls gh | grep -c "Agentic review Blocked" || true)" "0"
}

@test "a finding not triaged blocks a covered branch" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --title "five is wrong" > /dev/null

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(status_calls)" "state=failure"
  assert_contains "$(status_calls)" "description=Blocked: 1 not triaged."
}

@test "a P1 kept on purpose blocks a covered branch" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --left "by design" --verdict intentional > /dev/null

  run agentic_review publish
  assert_contains "$(status_calls)" "state=failure"
  assert_contains "$(status_calls)" "description=Blocked: 1 security, P0 or P1 kept on purpose."
}

@test "a P1 already on the default branch or deferred to its own ticket does not block" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --left "on main too" --verdict pre-existing > /dev/null
  agentic_review finding --kind security --title "leaks five" --left "own ticket" --verdict deferred > /dev/null

  run agentic_review publish
  assert_contains "$(status_calls)" "state=success"
}

@test "a fixed P1 does not block a covered branch" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --fixed "spelled out" > /dev/null

  run agentic_review publish
  assert_contains "$(status_calls)" "state=success"
}

@test "a finding not triaged blocks a stale branch too" {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --title "five is wrong" > /dev/null
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"

  run agentic_review publish
  assert_contains "$(status_calls)" "state=failure"
}

@test "becoming blocked posts a short notice, once" {
  review_branch
  agentic_review publish > /dev/null
  export MOCK_COMMENTS=$'101\thttps://github.com/acme/app/pull/12#issuecomment-101\n'
  agentic_review finding --kind bug --title "six is wrong" > /dev/null

  agentic_review publish > /dev/null
  agentic_review publish > /dev/null
  assert_equal "$(stub_calls gh | grep -c "body=Agentic review Blocked: 1 not triaged.")" "1"
}

@test "a finding left unfixed must say whether it was wrong, intentional, pre-existing or deferred" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null

  run agentic_review finding --kind bug --title "five is wrong" --left "by design"
  assert_equal "$status" 2
  assert_contains "$output" "--left needs --verdict"
}

@test "the comment shows why each finding was left unfixed" {
  review_branch

  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| f1 | bug | five is wrong | **Waiting for you above.** intentional: by design |"
}

@test "a finding dismissed as wrong must say how far the fact clearing it was proven" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null

  run agentic_review finding --kind bug --title "five is wrong" --left "a.txt:5 is never read" --verdict wrong
  assert_equal "$status" 2
  assert_contains "$output" "--verdict wrong needs --proof"
}

@test "a security, P0 or P1 finding is dismissed as wrong only on code that was run" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null

  run agentic_review finding --kind security --title "leaks five" --left "a.txt:5 is public" --verdict wrong --proof cited
  assert_equal "$status" 2
  run agentic_review finding --kind bug --severity P1 --title "five is wrong" --left "never read" --verdict wrong --proof walked
  assert_equal "$status" 2
  run agentic_review finding --kind bug --severity P1 --title "five is wrong" --left "never read: script output" --verdict wrong --proof ran
  assert_equal "$status" 0
}

@test "the comment shows how far a dismissed finding was proven" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --title "five is wrong" --left "a.txt:5 is never read" --verdict wrong --proof cited > /dev/null

  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| f1 | bug | five is wrong | wrong (cited): a.txt:5 is never read |"
}

@test "the comment opens on the merge risk, before the passes" {
  review_branch

  agentic_review publish > /dev/null
  comment="$(cat "$STUB_DIR/comment.md")"
  assert_equal "$(sed -n 2,4p "$STUB_DIR/comment.md")" $'### Agentic review\n\n**Merge risk: medium**'
  assert_not_contains "$comment" "- Findings:"
  assert_contains "$comment" "- Categories not assessed"
}

@test "the summary recorded in navette keeps the review without any HTML nor state marker" {
  review_branch
  agentic_review finding --kind nit --title "typo" --fixed "spelled right" > /dev/null

  summary="$(agentic_review show --markdown)"
  assert_equal "$(head -n 3 <<<"$summary")" $'### Agentic review\n\n**Merge risk: medium**'
  assert_contains "$summary" "#### Fixed findings (1)"
  assert_contains "$summary" "| f1 | bug | five is wrong |"
  assert_not_contains "$summary" "<"
}

@test "a covered head needs no coverage line, a stale one says so" {
  review_branch
  agentic_review publish > /dev/null
  assert_not_contains "$(cat "$STUB_DIR/comment.md")" "Covered"

  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"
  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" "Stale: the head commit"
}

@test "verification gaps are counted, their text is left to the proof comment" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review risk --verification "five is never rendered" --verification "six neither" > /dev/null

  agentic_review publish > /dev/null
  comment="$(cat "$STUB_DIR/comment.md")"
  assert_contains "$comment" $'**Merge risk: medium**\n- Verification: 2 gaps, under Not verified in the proof comment'
  assert_not_contains "$comment" "never rendered"
}

@test "a decision longer than one sentence is refused" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  run agentic_review finding --kind bug --title "five is wrong" --verdict intentional \
    --left "$(printf 'because %.0s' {1..30})"
  assert_equal "$status" 2
  assert_contains "$output" "at most 200"
}

@test "a branch with every finding fixed and no gap in any category is a low merge risk" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --fixed "spelled out" > /dev/null
  agentic_review finding --kind bug --title "six is wrong" --left "on main too" --verdict pre-existing > /dev/null

  run agentic_review risk
  assert_equal "$output" "low"
  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" $'**Merge risk: low**\n- No gap in alignment, impact, verification, rollback cost or error detection'
}

@test "only the categories with a gap are listed, and any gap is a medium merge risk" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review risk --alignment "renames five, not in the description" --error-detection "a.txt errors are swallowed" > /dev/null

  agentic_review publish > /dev/null
  comment="$(cat "$STUB_DIR/comment.md")"
  assert_contains "$comment" $'**Merge risk: medium**\n- Alignment: renames five, not in the description\n- Error detection: a.txt errors are swallowed\n\n| Pass |'
  assert_not_contains "$comment" "- Impact:"
}

@test "a one-way door or a P1 shipped unfixed is a high merge risk, without changing the status" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  run agentic_review risk --rollback-cost "drops the column holding five"
  assert_equal "$output" "high"

  agentic_review risk > /dev/null
  agentic_review finding --kind security --title "leaks five" --left "own ticket" --verdict deferred > /dev/null
  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" "**Merge risk: high**"
  assert_contains "$(cat "$STUB_DIR/comment.md")" "| f1 | security | leaks five | **Waiting for you above.** deferred: own ticket |"
  assert_contains "$(status_calls)" "state=success"
}

@test "categories assessed before the last changes say so" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review risk > /dev/null
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"

  agentic_review publish > /dev/null
  assert_contains "$(cat "$STUB_DIR/comment.md")" "before the last changes"
}

@test "a head covered by a pass after the merge risk was assessed is not published until it is assessed again" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review risk > /dev/null
  sed -i.bak 's/^6$/six/' a.txt && rm a.txt.bak
  git commit -qam "fixup! Spell five"
  agentic_review start --reviewer Codex --effort medium --scope "fixes of Codex 1" > /dev/null

  run agentic_review publish
  assert_equal "$status" 2
  assert_contains "$output" "run \`agentic-review risk\` again"
  assert_equal "$(write_calls)" ""

  agentic_review risk > /dev/null
  run agentic_review publish
  assert_equal "$status" 0
  assert_not_contains "$(cat "$STUB_DIR/comment.md")" "before the last changes"
}

@test "a one-way door waits for a human before an agent merges" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review risk --rollback-cost "drops the column holding five" > /dev/null
  agentic_review publish > /dev/null

  run agentic_review gate
  assert_equal "$status" 1
  assert_contains "$output" "rollback cost \"drops the column holding five\": a one-way door waits for a human"
}

mitigate_five() {
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --mitigated "spelled out in a.txt only" \
    --at a.txt:5 --question "Is leaving b.txt as is OK?" --scenario "b.txt line 5 still says 5 after a rebase" \
    --residual "b.txt keeps the digit" --cost "two spellings" --alternative "spell it in b.txt too" "$@"
}

@test "a P1 whose fix was run no longer waits for a human, one fixed on reasoning alone does" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P1 --title "five is wrong" --fixed "spelled out" --proof ran > /dev/null
  agentic_review finding --kind bug --severity P1 --title "six is wrong" --fixed "spelled out" > /dev/null
  agentic_review publish > /dev/null

  run agentic_review gate
  assert_not_contains "$output" "five is wrong"
  assert_contains "$output" "f2 bug P1 \"six is wrong\": P0 and P1 wait for a human unless the fix carries --proof ran or reproduced"
}

@test "a security finding waits for a human even with a fix that was run" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  agentic_review finding --kind security --title "leaks five" --fixed "masked" --proof ran > /dev/null
  agentic_review publish > /dev/null

  run agentic_review gate
  assert_contains "$output" "f1 security \"leaks five\": security waits for a human, fixed or not"
}

@test "a partial fix is refused without what the human needs to settle it" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null

  run agentic_review finding --kind bug --severity P1 --title "five is wrong" --mitigated "a.txt only" --at a.txt:5
  assert_equal "$status" 2
  assert_contains "$output" "needs --question, --scenario, --residual, --cost, --alternative"
}

@test "a partial fix waits for a human, on top of the comment, under the id of the findings table" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  mitigate_five > /dev/null
  agentic_review publish > /dev/null
  comment="$(cat "$STUB_DIR/comment.md")"
  head="$(git rev-parse HEAD)"

  assert_contains "$comment" $'#### Waiting for you (1)\n\n**f1 · bug P1 · five is wrong**\nIs leaving b.txt as is OK?\n\n- Scenario: b.txt line 5 still says 5 after a rebase'
  assert_contains "$comment" "- Fix: [a.txt:5](https://github.com/acme/app/blob/$head/a.txt#L5): spelled out in a.txt only"
  assert_contains "$comment" $'- Still possible: b.txt keeps the digit\n- Cost: two spellings\n- Alternative: spell it in b.txt too\n\nReply yes to merge as is.\n\n| Pass |'
  assert_contains "$comment" "| f1 | bug P1 | Codex 1 | five is wrong | **Partly, waiting for you above.** spelled out in a.txt only |"
  assert_contains "$comment" "**Merge risk: high**"
}

@test "a partial fix keeps an agent from merging and points to the comment to read" {
  agentic_review start --reviewer Codex --scope "whole branch" > /dev/null
  mitigate_five > /dev/null
  agentic_review publish > /dev/null

  run agentic_review gate
  assert_equal "$status" 1
  assert_contains "$output" "f1 bug P1 \"five is wrong\": fixed only partly, the trade-off waits for a human"
  assert_contains "$output" "Paste in Needs you: https://github.com/acme/app/pull/12#issuecomment-101"
}

stub_reviewer_sources() {
  stub gh 'case "$*" in
  "pr view --json"*)
    printf "{\"number\":12,\"url\":\"https://github.com/acme/app/pull/12\",\"author\":{\"login\":\"me\"},\"headRefOid\":\"abc\",\"baseRefName\":\"main\",\"state\":\"OPEN\"}\n" ;;
  "api repos/acme/app/rules/branches/main") echo "[{\"type\":\"pull_request\",\"parameters\":{\"required_approving_review_count\":1}}]" ;;
  *"contents/.github/CODEOWNERS"*) [ -n "$MOCK_CODEOWNERS" ] && printf "%b" "$MOCK_CODEOWNERS" || exit 1 ;;
  *"contents/CONTRIBUTING.md"*) echo "Then request a review from @acme/app-tech or @acme/ghost-team." ;;
  *"contents/"*) exit 1 ;;
  "pr view https://github.com/acme/app/pull/12 --json reviewDecision") echo "{\"reviewDecision\":\"REVIEW_REQUIRED\"}" ;;
  "pr view https://github.com/acme/app/pull/12 --json files") echo "{\"files\":[{\"path\":\"docs/api.md\"}]}" ;;
  "api orgs/acme/teams/ghost-team") exit 1 ;;
  "api orgs/acme/teams/"*|"api users/"*) echo "{}" ;;
  *) cat > /dev/null ;;
esac'
}

@test "a ruleset that names no reviewer falls back to the existing teams of CONTRIBUTING.md" {
  stub_reviewer_sources
  run agentic_review reviewer
  assert_equal "$status" 0
  assert_contains "$output" "acme/app-tech"
  assert_contains "$output" "acme/ghost-team, which does not exist"
  assert_equal "$(echo "$output" | grep -c '^acme/')" "1"
}

@test "the owners of the changed files in CODEOWNERS come before CONTRIBUTING.md" {
  export MOCK_CODEOWNERS='* @acme/app-tech\n/docs/ @acme/writers dorine\n'
  stub_reviewer_sources
  run agentic_review reviewer
  assert_equal "$status" 0
  assert_equal "$output" "acme/writers"
}

leave_pre_existing() {
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P2 --title "b.txt counts from one" \
    --left "already on main" --verdict pre-existing --at b.txt:1 > /dev/null
}

ticket_calls() {
  stub_calls gh | grep "^issue " || true
}

versioned_tickets() {
  printf 'tickets:\n  tracker: github\n%s' "${1:-}" > .agentic-review.yml
  git add .agentic-review.yml && git commit -qm "Enable tickets"
}

@test "without a configuration file, a pre-existing finding files no ticket and the gate does not ask for one" {
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_equal "$(ticket_calls)" ""

  run agentic_review gate
  assert_not_contains "$output" "without a ticket"
}

@test "the versioned configuration files a ticket for a pre-existing finding and the gate accepts it" {
  versioned_tickets '  labels: [tech-debt]
'
  leave_pre_existing

  run agentic_review gate
  assert_contains "$output" "f1 bug P2 \"b.txt counts from one\": left as pre-existing without a ticket"

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$output" "f1: ticket created: https://github.com/acme/app/issues/77"
  assert_contains "$(ticket_calls)" "issue create -R acme/app --title b.txt counts from one --body-file - --label tech-debt"
  assert_not_contains "$(ticket_calls)" "--assignee"
  assert_contains "$(cat "$STUB_DIR/issue.md")" "https://github.com/acme/app/pull/12"
  assert_contains "$(cat "$STUB_DIR/issue.md")" "b.txt:1"
  assert_contains "$(cat "$STUB_DIR/comment.md")" "Ticket: https://github.com/acme/app/issues/77"

  run agentic_review gate
  assert_not_contains "$output" "without a ticket"
}

@test "the local override assigns the ticket to me, and stays out of git" {
  versioned_tickets
  printf 'tickets:\n  assignee: me\n' > .agentic-review.local.yml
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(ticket_calls)" "--assignee @me"
  assert_equal "$(git status --porcelain)" ""
}

@test "a local override committed by mistake is refused" {
  versioned_tickets
  printf 'tickets:\n  assignee: me\n' > .agentic-review.local.yml
  git add -f .agentic-review.local.yml && git commit -qm "Commit the local rules"
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 2
  assert_contains "$output" ".agentic-review.local.yml is tracked by git"
  assert_equal "$(write_calls)" ""
}

@test "an open ticket with the same title is reused, not duplicated" {
  versioned_tickets
  export MOCK_ISSUES='[{"url":"https://github.com/acme/app/issues/40","title":"B.txt counts from one"}]'
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$output" "f1: open ticket already there, recorded: https://github.com/acme/app/issues/40"
  assert_equal "$(stub_calls gh | grep "issue create" || true)" ""
}

@test "in propose mode nothing is created and the gate waits for the ticket filed by hand" {
  versioned_tickets '  mode: propose
'
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$output" "f1: ticket to file in acme/app"
  assert_equal "$(stub_calls gh | grep "issue create" || true)" ""

  run agentic_review gate
  assert_contains "$output" "without a ticket"

  agentic_review finding --id f1 --ticket https://github.com/acme/app/issues/41 > /dev/null
  run agentic_review gate
  assert_not_contains "$output" "without a ticket"
}

@test "the local override of the main checkout applies in its worktrees" {
  versioned_tickets
  printf 'tickets:\n  assignee: me\n' > .agentic-review.local.yml
  git switch -q main
  git worktree add -q "$BATS_TEST_TMPDIR/worktree" feature
  cd "$BATS_TEST_TMPDIR/worktree"
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(ticket_calls)" "--assignee @me"
  assert_equal "$(git -C "$REPO" status --porcelain)" ""
}

stub_ntn() {
  stub ntn 'case "$*" in
  "whoami --json") echo "{\"bot\":{\"workspace_name\":\"Morris\",\"owner\":{\"user\":{\"id\":\"user-me\"}}}}" ;;
  "api /v1/data_sources/"*) echo "{\"properties\":{\"Projet\":{\"type\":\"title\"},\"Statut\":{\"type\":\"select\"},\"Type\":{\"type\":\"multi_select\"},\"Owner\":{\"type\":\"people\"}}}" ;;
  "datasources query"*) printf "{\"results\":%s}" "${MOCK_PAGES:-[]}" ;;
  "api /v1/pages -X POST -d "*) printf "%s" "${*:6}" > "$STUB_DIR/page.json"; echo "{\"url\":\"https://app.notion.com/p/b-txt-counts-from-one-77\"}" ;;
esac'
}

notion_tickets() {
  printf 'tickets:\n  tracker: notion\n  data_source: ds-1\n  workspace: Morris\n%s' "${1:-}" > .agentic-review.yml
  git add .agentic-review.yml && git commit -qm "Enable Notion tickets"
}

@test "a Notion data source gets a card for a pre-existing finding, with its properties, and the gate accepts it" {
  stub_ntn
  notion_tickets '  properties:
    Statut: Backlog
    Type: [Dev]
  closed:
    Statut: [Done]
'
  printf 'tickets:\n  properties:\n    Owner: me\n' > .agentic-review.local.yml
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$output" "f1: ticket created: https://app.notion.com/p/b-txt-counts-from-one-77"
  assert_contains "$(stub_calls ntn)" '{"property": "Statut", "select": {"does_not_equal": "Done"}}'
  page="$(cat "$STUB_DIR/page.json")"
  assert_contains "$page" '"data_source_id": "ds-1"'
  assert_contains "$page" '"Statut": {"select": {"name": "Backlog"}}'
  assert_contains "$page" '"Type": {"multi_select": [{"name": "Dev"}]}'
  assert_contains "$page" '"Owner": {"people": [{"id": "user-me"}]}'
  assert_contains "$page" '"Projet": {"title": [{"type": "text", "text": {"content": "b.txt counts from one"}}]}'
  assert_contains "$page" '"url": "https://github.com/acme/app/pull/12"'
  assert_not_contains "$page" "agentic-review-ticket"

  run agentic_review gate
  assert_not_contains "$output" "without a ticket"
}

@test "an open Notion card with the same title is reused, not duplicated" {
  stub_ntn
  notion_tickets
  export MOCK_PAGES='[{"url":"https://app.notion.com/p/40","properties":{"Projet":{"title":[{"plain_text":"B.txt counts"},{"plain_text":" from one"}]}}}]'
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$output" "f1: open ticket already there, recorded: https://app.notion.com/p/40"
  assert_equal "$(stub_calls ntn | grep "/v1/pages" || true)" ""
}

@test "ntn logged in to another Notion workspace files nothing" {
  stub_ntn
  notion_tickets '  workspace: Nina
'
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 2
  assert_contains "$output" "not Nina"
  assert_equal "$(stub_calls ntn | grep "/v1/pages" || true)" ""
}

@test "GitHub and Linear keys are refused with tracker notion" {
  notion_tickets '  assignee: me
'
  leave_pre_existing

  run agentic_review publish
  assert_equal "$status" 2
  assert_contains "$output" "tickets.assignee do not apply to tracker notion"
}

@test "a Notion card keeps a finding title holding a link verbatim, so the next review finds it again" {
  stub_ntn
  notion_tickets
  agentic_review start --reviewer Codex --effort xhigh --scope "whole branch" > /dev/null
  agentic_review finding --kind bug --severity P2 --title "Broken [event](https://example.org/e) link" \
    --left "already on main" --verdict pre-existing --at b.txt:1 > /dev/null

  run agentic_review publish
  assert_equal "$status" 0
  assert_contains "$(cat "$STUB_DIR/page.json")" '"Projet": {"title": [{"type": "text", "text": {"content": "Broken [event](https://example.org/e) link"}}]}'
}
