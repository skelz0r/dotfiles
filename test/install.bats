#!/usr/bin/env bats

load helpers

setup() {
  setup_sandbox
  stub nvim
  stub sudo
  stub gpgconf
  stub syncthing
  stub launchctl
  stub defaults 'exit 1'
  stub npx 'mkdir -p "$HOME/.agents/skills/${*: -5:1}"'
  stub git 'if [[ "$1" == clone ]]; then mkdir -p "${!#}"; exit 0; fi
exec /usr/bin/git "$@"'
}

install() {
  "$REPO_ROOT/install.sh" "$@"
}

backup_files() {
  find "$HOME/.dotfiles_backup" -type f 2>/dev/null | sort
}

@test "a regular file in the way of a symlink is backed up before being replaced" {
  mkdir -p "$HOME/.config/nvim"
  echo mine > "$HOME/.config/nvim/coc-settings.json"

  install > /dev/null

  assert_equal "$(readlink "$HOME/.config/nvim/coc-settings.json")" "$REPO_ROOT/config/coc-settings.json"
  local backup
  backup="$(backup_files)"
  assert_contains "$backup" "/coc-settings.json"
  assert_equal "$(cat "$backup")" "mine"
}

@test "a directory in the way holding a dangling symlink is backed up and replaced" {
  mkdir -p "$HOME/.claude/skills/kept"
  echo mine > "$HOME/.claude/skills/kept/SKILL.md"
  ln -s "$HOME/nowhere" "$HOME/.claude/skills/dangling"

  run install
  assert_equal "$status" 0

  assert_equal "$(readlink "$HOME/.claude/skills")" "$HOME/.agents/skills"
  assert_equal "$(cat "$HOME"/.dotfiles_backup/*/skills/kept/SKILL.md)" "mine"
}

@test "--dry-run neither replaces a file in the way nor backs it up" {
  mkdir -p "$HOME/.config/nvim"
  echo mine > "$HOME/.config/nvim/coc-settings.json"
  local before
  before="$(snapshot_tree "$HOME")"

  run install --dry-run
  assert_equal "$status" 0
  assert_contains "$output" "Would: backup"
  assert_equal "$(snapshot_tree "$HOME")" "$before"
  assert_equal "$(backup_files)" ""
}

@test "two successive runs leave HOME in the same state without new backups" {
  install > /dev/null
  local first first_backups
  first="$(snapshot_tree "$HOME")"
  first_backups="$(backup_files)"

  run install
  assert_equal "$status" 0
  assert_not_contains "$output" "Backed up"
  assert_equal "$(snapshot_tree "$HOME")" "$first"
  assert_equal "$(backup_files)" "$first_backups"
}

@test "a fresh install links the dotfiles and makes no backup" {
  install > /dev/null

  assert_equal "$(readlink "$HOME/.zshrc")" "$REPO_ROOT/zshrc"
  assert_equal "$(readlink "$HOME/.claude/CLAUDE.md")" "$REPO_ROOT/claude/CLAUDE.md"
  assert_equal "$(readlink "$HOME/.agents/skills/tidy-commits")" "$REPO_ROOT/agents/skills/tidy-commits/"
  [[ -f "$HOME/.claude/commands/plan.md" && ! -L "$HOME/.claude/commands/plan.md" ]]
  assert_equal "$(backup_files)" ""
}

@test "the Superdocu Claude account shares the global config, never its login" {
  mkdir -p "$HOME/.claude/hooks" "$HOME/.claude/agents"
  echo '{}' > "$HOME/.claude/settings.json"
  echo '{"oauthAccount":"global"}' > "$HOME/.claude/.claude.json"

  run install
  assert_equal "$status" 0

  local shared
  for shared in CLAUDE.md skills hooks agents commands statusline-command.sh settings.json; do
    assert_equal "$(readlink "$HOME/.claude-superdocu/$shared")" "$HOME/.claude/$shared"
  done
  assert_missing "$HOME/.claude-superdocu/.claude.json" "$HOME/.claude-superdocu/projects"
}

@test "Antigravity keeps all its prompt history and its other settings, after a backup" {
  local settings="$HOME/.gemini/antigravity-cli/settings.json"
  mkdir -p "$(dirname "$settings")"
  echo '{"trustedWorkspaces":["/work/app"]}' > "$settings"

  run install
  assert_equal "$status" 0
  assert_equal "$(jq -c . "$settings")" '{"trustedWorkspaces":["/work/app"],"historySize":-1}'
  assert_equal "$(cat $(backup_files))" '{"trustedWorkspaces":["/work/app"]}'
}

@test "unreadable Antigravity settings are left alone" {
  local settings="$HOME/.gemini/antigravity-cli/settings.json"
  mkdir -p "$(dirname "$settings")"
  echo '{broken' > "$settings"

  run install
  assert_equal "$status" 0
  assert_contains "$output" "not valid JSON"
  assert_equal "$(cat "$settings")" '{broken'
}

@test "Claude keeps its transcripts more than six months" {
  jq -e '.cleanupPeriodDays > 184' "$REPO_ROOT/claude/managed-settings.json" > /dev/null
}

@test "install never writes inside the repository" {
  local before
  before="$(cd "$REPO_ROOT" && git status --porcelain)"

  install > /dev/null
  install > /dev/null

  assert_equal "$(cd "$REPO_ROOT" && git status --porcelain)" "$before"
}

@test "an existing ssh config is left alone" {
  mkdir -p "$HOME/.ssh"
  echo "Host mine" > "$HOME/.ssh/config"

  run install
  assert_equal "$status" 0
  assert_contains "$output" "SSH config exists, skipping"
  assert_equal "$(cat "$HOME/.ssh/config")" "Host mine"
  [[ ! -L "$HOME/.ssh/config" ]]
}

@test "privileged and interactive steps go through stubs only outside dry-run" {
  install > /dev/null
  assert_contains "$(stub_calls sudo)" "managed-settings.json"
  assert_contains "$(stub_calls gpgconf)" "--kill gpg-agent"

  rm -f "$STUB_DIR"/*.calls
  install --dry-run > /dev/null
  assert_equal "$(stub_calls sudo)" ""
  assert_equal "$(stub_calls gpgconf)" ""
}

@test "an already installed Ruby is not installed again" {
  local wanted
  wanted="$(cat "$REPO_ROOT/ruby-version")"
  stub gem
  stub rbenv 'case "$1" in
  versions) echo "  '"$wanted"'"; for i in $(seq 5000); do echo "  9.9.$i"; done ;;
  prefix) [[ "$2" == '"$wanted"' ]] ;;
esac'

  run install
  assert_equal "$status" 0

  assert_contains "$output" "Ruby $wanted already installed"
  [[ "$(stub_calls rbenv)" != *install* ]]
}

@test "a locked third-party skill is installed only when missing, never updated" {
  mkdir -p "$HOME/.agents/skills/find-skills"

  install > /dev/null

  assert_equal "$(readlink "$HOME/.agents/.skill-lock.json")" "$REPO_ROOT/agents/skill-lock.json"
  assert_contains "$(stub_calls npx)" "skills add https://github.com/cloudflare/security-audit-skill.git --skill security-audit --global"
  assert_not_contains "$(stub_calls npx)" "find-skills"

  rm -f "$STUB_DIR/npx.calls"
  install > /dev/null
  install --dry-run > /dev/null
  assert_equal "$(stub_calls npx)" ""
}
