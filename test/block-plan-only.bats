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
