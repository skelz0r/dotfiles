#!/usr/bin/env bats
#
# plan-only marks a worktree; block-plan-only.sh, the PreToolUse hook,
# refuses to change it or post from it while it is marked.
#

load helpers

setup() {
  setup_sandbox
  export PATH="$PATH:$(dirname "$(command -v jq)"):$(dirname "$(command -v git)")"
  export PLAN_ONLY_STATE_DIR="$BATS_TEST_TMPDIR/plan-only"
  PRIMARY="$BATS_TEST_TMPDIR/repo"
  git init -q -b main "$PRIMARY"
  git -C "$PRIMARY" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$PRIMARY" worktree add -q "$PRIMARY/worktrees/topic" -b feature/topic
  git -C "$PRIMARY" worktree add -q "$PRIMARY/worktrees/other" -b feature/other
  PRIMARY="$(cd "$PRIMARY" && pwd -P)"
  TOPIC="$PRIMARY/worktrees/topic"
  OTHER="$PRIMARY/worktrees/other"
}

hook() {
  printf '%s' "$1" | "$REPO_ROOT/claude/hooks/block-plan-only.sh"
}

tool_call() {
  jq -cn --arg tool "$1" --arg cwd "$2" --argjson input "$3" '{tool_name: $tool, cwd: $cwd, tool_input: $input}'
}

edit_of() {
  tool_call Edit "$2" "$(jq -cn --arg path "$1" '{file_path: $path, old_string: "a", new_string: "b"}')"
}

bash_in() {
  tool_call Bash "$1" "$(jq -cn --arg command "$2" '{command: $command}')"
}

@test "without any worktree in plan mode, everything goes through, even an unreadable call" {
  run hook "not json"
  assert_equal "$status" 0
  run hook "$(bash_in "$TOPIC" "git commit -m x")"
  assert_equal "$status" 0
}

@test "a worktree in plan mode cannot be edited, the rest of the machine can" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "$(edit_of "$TOPIC/app/models/user.rb" "$TOPIC")"
  assert_equal "$status" 2
  assert_contains "$output" "plan mode"
  run hook "$(tool_call Write "$OTHER" "$(jq -cn --arg path "$TOPIC/new.md" '{file_path: $path, content: "x"}')")"
  assert_equal "$status" 2
  run hook "$(edit_of "$OTHER/app.rb" "$TOPIC")"
  assert_equal "$status" 0
  run hook "$(edit_of "$BATS_TEST_TMPDIR/plan.md" "$TOPIC")"
  assert_equal "$status" 0
}

@test "a session in plan mode reads git but cannot commit, push or open a pull request" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  local command
  for command in "git commit -m wip" "git push origin HEAD" "cd x && git -C . commit -am y" "gh pr create --fill" "gh issue comment 12 --body x" "gh api repos/a/b/issues/1/comments -X POST -f body=x"; do
    run hook "$(bash_in "$TOPIC/app" "$command")"
    assert_equal "$status" 2
  done
  for command in "git status" "git log --all --since=2026-01-01" "gh pr list" "gh api repos/a/b/pulls"; do
    run hook "$(bash_in "$TOPIC" "$command")"
    assert_equal "$status" 0
  done
}

@test "a command run elsewhere that commits in a worktree in plan mode is refused" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "$(bash_in "$OTHER" "git -C $TOPIC commit -m x")"
  assert_equal "$status" 2
  run hook "$(bash_in "$OTHER" "git commit -m x")"
  assert_equal "$status" 0
}

@test "a session in plan mode cannot write to Linear" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "$(tool_call mcp__linear-server__save_comment "$TOPIC" '{"issueId": "X-1", "body": "x"}')"
  assert_equal "$status" 2
  run hook "$(tool_call mcp__linear-server__list_issues "$TOPIC" '{}')"
  assert_equal "$status" 0
  run hook "$(tool_call mcp__linear-server__save_comment "$OTHER" '{"issueId": "X-1", "body": "x"}')"
  assert_equal "$status" 0
}

@test "the order to implement lifts plan mode" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run "$REPO_ROOT/bin/plan-only" status "$TOPIC/"
  assert_equal "$status" 0
  "$REPO_ROOT/bin/plan-only" off "$TOPIC"
  run hook "$(bash_in "$TOPIC" "git commit -m x")"
  assert_equal "$status" 0
  run "$REPO_ROOT/bin/plan-only" status "$TOPIC"
  assert_equal "$status" 1
}

@test "a primary checkout is never put in plan mode, which would freeze its worktrees" {
  run "$REPO_ROOT/bin/plan-only" on "$PRIMARY"
  assert_equal "$status" 2
  run hook "$(edit_of "$TOPIC/a.rb" "$TOPIC")"
  assert_equal "$status" 0
}

@test "the mark of a removed worktree is dropped" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  git -C "$PRIMARY" worktree remove --force "$TOPIC"
  run hook "$(bash_in "$OTHER" "git commit -m x")"
  assert_equal "$status" 0
  assert_equal "$(ls -A "$PLAN_ONLY_STATE_DIR")" ""
}

@test "an unreadable call naming a worktree in plan mode is refused" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "{broken $TOPIC/a.rb"
  assert_equal "$status" 2
  run hook "{broken elsewhere"
  assert_equal "$status" 0
}

matched_by_the_settings() {
  jq -e --arg tool "$1" '[.hooks.PreToolUse[] | select(.hooks[].command | contains("block-plan-only")) | .matcher as $matcher
    | $tool | test("^(" + $matcher + ")$")] | any' "$REPO_ROOT/claude/managed-settings.json" > /dev/null
}

@test "a session in plan mode reads Linear but cannot write to it, whatever the name of the tool" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  local tool
  for tool in CreateIssue PostComment UpdateIssue DeleteIssue MergePullRequest BulkUpdateIssue ResolveComment PrepareFileUpload create_comment; do
    matched_by_the_settings "mcp__linear-server__$tool"
    run hook "$(tool_call "mcp__linear-server__$tool" "$TOPIC" '{}')"
    assert_equal "$status" 2
  done
  for tool in GetPullRequestDiff ListIssues SearchEntities RetrieveEntities DescribeEntityTypes QueryIssueActivity ReadFile AggregateProjects CheckTriageResponsibility ViewImage ExtractImages SuggestIssueProperties get_issue search_documentation; do
    run hook "$(tool_call "mcp__linear-server__$tool" "$TOPIC" '{}')"
    assert_equal "$status" 0
  done
}

@test "a session in plan mode cannot post to GitHub through any form of gh" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  local command
  for command in "gh api repos/a/b/issues/1/comments -f body=hi" "gh api --method=PATCH repos/a/b/issues/1" \
    "gh api graphql -f query='mutation { addComment(input: {}) { id } }'" "gh pr close 3" "gh pr ready 3" \
    "gh issue reopen 3" "gh release create v1" "gh -R a/b pr create" "gh pr -R a/b comment 3 --body x"; do
    run hook "$(bash_in "$TOPIC" "$command")"
    assert_equal "$status" 2
  done
  for command in "gh -R a/b pr view 3 --comments" "gh pr checks 3" "gh release list" "gh run view 12 --log-failed" \
    "gh api -X GET search/issues -f q=bug" "gh api graphql -f query='query { viewer { login } }'"; do
    run hook "$(bash_in "$TOPIC" "$command")"
    assert_equal "$status" 0
  done
}

@test "a session in plan mode cannot commit behind options, a launcher or a loop" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  local command
  for command in "git --no-pager commit -m x" "git revert HEAD" "timeout 60 git push" "if true; then git commit -m x; fi" "bash -c 'git commit -m x'"; do
    run hook "$(bash_in "$TOPIC" "$command")"
    assert_equal "$status" 2
  done
}

@test "a session in plan mode cannot commit from a script it writes and runs at once" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "$(bash_in "$TOPIC" "cat > /tmp/fix.sh << 'END'
git add app.rb; git commit -q -m x
END
bash /tmp/fix.sh")"
  assert_equal "$status" 2
  run hook "$(bash_in "$TOPIC" "bash << 'END'
git push
END")"
  assert_equal "$status" 2
}

@test "a plan that mentions git commit can be written outside the worktree" {
  "$REPO_ROOT/bin/plan-only" on "$TOPIC"
  run hook "$(bash_in "$TOPIC" "cat > /tmp/plan.md << 'END'
Then git commit and gh pr create
END")"
  assert_equal "$status" 0
}
