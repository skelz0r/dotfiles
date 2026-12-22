#!/usr/bin/env bats

load ../helpers

setup() {
  setup_sandbox
  export ZDOTDIR="$HOME"
  export SSH_AUTH_SOCK=/dev/null
  ln -s "$REPO_ROOT/zshrc" "$HOME/.zshrc"
  ln -s "$REPO_ROOT/zshenv" "$HOME/.zshenv"
  ln -s "$REPO_ROOT/aliases" "$HOME/.aliases"
  ln -s "$REPO_ROOT/zsh" "$HOME/.zsh"
}

now_ms() {
  perl -MTime::HiRes=time -e 'printf "%d", time * 1000'
}

@test "an interactive zsh starts cleanly with the repository config" {
  run zsh -ic exit
  assert_equal "$status" 0
  assert_equal "$output" ""
}

@test "zsh startup stays under the time budget" {
  local max_ms="${DOTFILES_ZSH_STARTUP_MAX_MS:-1000}"
  zsh -ic exit
  local start end elapsed
  start=$(now_ms)
  zsh -ic exit
  end=$(now_ms)
  elapsed=$((end - start))
  echo "startup: ${elapsed}ms (budget ${max_ms}ms)"
  [[ "$elapsed" -le "$max_ms" ]]
}

@test "entering a repository does not run the git of its bin directory" {
  mkdir -p "$BATS_TEST_TMPDIR/repo/bin"
  printf '#!/bin/sh\ntouch "%s/ran"\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/repo/bin/git"
  chmod +x "$BATS_TEST_TMPDIR/repo/bin/git"
  run zsh -ic "cd '$BATS_TEST_TMPDIR/repo' && git_prompt_info; true"
  assert_equal "$status" 0
  assert_missing "$BATS_TEST_TMPDIR/ran"
}

@test "a relative PATH entry handed down by an old session is dropped" {
  mkdir -p "$BATS_TEST_TMPDIR/repo/bin"
  printf '#!/bin/sh\ntouch "%s/ran"\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/repo/bin/only-in-the-repository"
  chmod +x "$BATS_TEST_TMPDIR/repo/bin/only-in-the-repository"
  PATH="./bin:$PATH" run zsh -ic "cd '$BATS_TEST_TMPDIR/repo' && only-in-the-repository"
  assert_equal "$status" 127
  assert_missing "$BATS_TEST_TMPDIR/ran"
}
