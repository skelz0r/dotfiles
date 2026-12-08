#!/usr/bin/env bats
#
# dotfiles-test --changed picks the tests of a diff, locally and in the
# CI: a selection too narrow gives a false green on every push, so each
# doubt must fall back to the full run.
#

load helpers

setup() {
  setup_sandbox
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
  REPO="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$REPO/bin" "$REPO/test/smoke"
  cp "$REPO_ROOT/bin/dotfiles-test" "$REPO/bin/"
  cp "$REPO_ROOT/test/lint.sh" "$REPO_ROOT/test/helpers.bash" "$REPO/test/"
  printf '#!/usr/bin/env bash\n' > "$REPO/bin/dagy"
  printf '#!/usr/bin/env bash\n' > "$REPO/bin/ci-slot"
  printf 'run "$REPO_ROOT/bin/ci-slot"\n' > "$REPO/test/ci-slot.bats"
  printf 'smoke\n' > "$REPO/test/smoke/help.bats"
  printf '# Docs\n' > "$REPO/README.md"
  printf 'set -g mouse on\n' > "$REPO/tmux.conf"
  git -C "$REPO" init -q -b master
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm base
  git -C "$REPO" checkout -qb feature
}

commit_change() {
  local path
  for path in "$@"; do
    echo "change" >> "$REPO/$path"
  done
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm change
}

plan() {
  cd "$REPO"
  run bin/dotfiles-test --changed "$@" --plan
}

@test "a changed bin without a dedicated test runs only its lint and --help" {
  commit_change bin/dagy
  plan master
  assert_equal "$status" 0
  assert_contains "$output" "bin/dagy: lint, --help"
  assert_contains "$output" "Run lint: bin/dagy"
  assert_contains "$output" "Run --help: dagy"
  assert_not_contains "$output" "Run bats"
  assert_not_contains "$output" "Full run"
}

@test "a changed bin with a bats that names it runs that bats too" {
  commit_change bin/ci-slot
  plan master
  assert_contains "$output" "Run --help: ci-slot"
  assert_contains "$output" "Run bats: test/ci-slot.bats"
}

@test "a change of the shared test helpers runs everything" {
  commit_change test/helpers.bash
  plan master
  assert_contains "$output" "Full run: test/helpers.bash"
}

@test "a change of the CI workflow runs everything" {
  mkdir -p "$REPO/.github/workflows"
  commit_change .github/workflows/test.yml
  plan master
  assert_contains "$output" "Full run: .github/workflows/test.yml"
}

@test "a changed markdown file alone runs nothing and succeeds" {
  commit_change README.md
  cd "$REPO"
  run bin/dotfiles-test --changed master
  assert_equal "$status" 0
  assert_contains "$output" "README.md: no test"
  assert_contains "$output" "Nothing to test"
}

@test "a path no rule knows runs everything" {
  commit_change tmux.conf
  plan master
  assert_contains "$output" "Full run: tmux.conf: no rule for this path"
}

@test "a deleted file runs everything" {
  git -C "$REPO" rm -q bin/dagy
  git -C "$REPO" commit -qm delete
  plan master
  assert_contains "$output" "Full run: bin/dagy: deleted or renamed"
}

@test "an empty, all-zero or absent base runs everything" {
  commit_change bin/dagy
  plan ""
  assert_contains "$output" "Full run: no base given"
  plan 0000000000000000000000000000000000000000
  assert_contains "$output" "Full run: no base given"
  plan 1234567890abcdef1234567890abcdef12345678
  assert_contains "$output" "Full run: base 1234567890abcdef1234567890abcdef12345678 is not a commit"
}

@test "uncommitted and untracked files are selected" {
  echo "change" >> "$REPO/bin/dagy"
  printf '#!/usr/bin/env bash\n' > "$REPO/bin/new-tool"
  plan master
  assert_contains "$output" "Run --help: dagy new-tool"
}

@test "changes landed on the base after the branch started are not selected" {
  commit_change bin/dagy
  git -C "$REPO" checkout -q master
  commit_change tmux.conf
  git -C "$REPO" checkout -q feature
  plan master
  assert_contains "$output" "Run --help: dagy"
  assert_not_contains "$output" "tmux.conf"
}
