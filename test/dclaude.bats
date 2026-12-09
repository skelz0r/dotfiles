#!/usr/bin/env bats
#
# dclaude picks the Claude account from the folder it runs in: a session
# started on the wrong account loses its login, history and connectors.
#

load helpers

setup() {
  setup_sandbox
  stub claude 'printf "%s|%s\n" "${CLAUDE_CONFIG_DIR:-global}" "$*"'
  unset CLAUDE_CONFIG_DIR
  mkdir -p "$HOME/work/superdocu/app" "$HOME/work/superdocu-worktrees/feature" "$HOME/work/acme"
  DCLAUDE="$REPO_ROOT/bin/dclaude"
}

@test "under ~/work/superdocu*, claude runs on the Superdocu account" {
  cd "$HOME/work/superdocu/app"
  assert_equal "$("$DCLAUDE" --resume abc)" "$HOME/.claude-superdocu|--dangerously-skip-permissions --resume abc"
  cd "$HOME/work/superdocu-worktrees/feature"
  assert_equal "$("$DCLAUDE")" "$HOME/.claude-superdocu|--dangerously-skip-permissions"
}

@test "elsewhere, claude keeps the global account" {
  cd "$HOME/work/acme"
  assert_equal "$("$DCLAUDE")" "global|--dangerously-skip-permissions"
  cd "$HOME"
  assert_equal "$("$DCLAUDE")" "global|--dangerously-skip-permissions"
}

@test "a CLAUDE_CONFIG_DIR already set is kept, in any folder" {
  cd "$HOME/work/superdocu"
  assert_equal "$(CLAUDE_CONFIG_DIR="$HOME/.claude" "$DCLAUDE")" "$HOME/.claude|--dangerously-skip-permissions"
  cd "$HOME/work/acme"
  assert_equal "$(CLAUDE_CONFIG_DIR=/other "$DCLAUDE" --config-dir)" "/other"
}

@test "--config-dir prints the account of the folder without starting claude" {
  cd "$HOME/work/superdocu"
  assert_equal "$("$DCLAUDE" --config-dir)" "$HOME/.claude-superdocu"
  cd "$HOME/work/acme"
  assert_equal "$("$DCLAUDE" --config-dir)" "$HOME/.claude"
  assert_equal "$(stub_calls claude)" ""
}
