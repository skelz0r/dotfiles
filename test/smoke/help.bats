#!/usr/bin/env bats

load ../helpers

setup() {
  local node
  node="$(command -v node || true)"
  setup_sandbox
  [[ -z "$node" ]] || export PATH="$PATH:$(dirname "$node")"
}

selected_bin_scripts() {
  local name
  if [[ -z "${DOTFILES_TEST_HELP_BINS+set}" ]]; then
    printf '%s\n' "$REPO_ROOT"/bin/*
    return
  fi
  for name in $DOTFILES_TEST_HELP_BINS; do
    echo "$REPO_ROOT/bin/$name"
  done
}

@test "every script of bin/ exits 0 on --help" {
  local failures="" script
  while IFS= read -r script; do
    [[ -f "$script" && -x "$script" ]] || continue
    if ! "$script" --help > /dev/null 2>&1; then
      failures+="$(basename "$script") "
    fi
  done < <(selected_bin_scripts)
  assert_equal "$failures" ""
}

@test "install.sh, symlink.sh and the git hooks exit 0 on --help" {
  "$REPO_ROOT/install.sh" --help > /dev/null
  "$REPO_ROOT/symlink.sh" --help > /dev/null
  "$REPO_ROOT/git-hooks/dispatch" --help > /dev/null
}

@test "--help prints a usage line" {
  run "$REPO_ROOT/bin/migration" --help
  assert_equal "$status" 0
  assert_contains "$output" "Usage:"
}
