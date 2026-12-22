#!/usr/bin/env bash
#
# block-plan-only.sh - Claude Code PreToolUse hook keeping a worktree in
# plan mode from being changed or posted from
#

set -euo pipefail

usage() {
  cat << USAGE
Usage: $(basename "$0") < hook-input.json

Claude Code PreToolUse hook. While bin/plan-only marks a worktree,
exits 2 with the reason on stderr on:
  - Edit, MultiEdit, Write or NotebookEdit of a file under it;
  - from a session whose cwd is under it, or a command naming it:
    git commit, push, merge, rebase, cherry-pick or am; gh pr create,
    merge, comment, review or edit; gh issue create, comment, close or
    edit; gh api with a write method;
  - from a session whose cwd is under it: Linear MCP tools that write
    (save_*, create_*, delete_*).
Without any mark it allows everything before reading its input.

Options:
  -h, --help    Show this help message
USAGE
  exit 0
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && usage

LIBRARY="${BASH_SOURCE[0]%/*}/lib/common.sh"
# shellcheck source=lib/common.sh
source "$LIBRARY" || { echo "Blocked: $LIBRARY is missing, so the tool call could not be checked" >&2; exit 2; }

STATE_DIR="${PLAN_ONLY_STATE_DIR:-$HOME/.local/state/plan-only}"
WRITE_COMMAND='(^|[;&|(`[:space:]])(git([[:space:]]+-[cC][[:space:]]+[^[:space:]]+)*[[:space:]]+(commit|push|merge|rebase|cherry-pick|am)|gh[[:space:]]+(pr[[:space:]]+(create|merge|comment|review|edit)|issue[[:space:]]+(create|comment|close|edit)|api[[:space:]].*(-X|--method)[[:space:]]*(POST|PATCH|PUT|DELETE)))([[:space:]]|$|[;&|)])'

shopt -s nullglob
MARKERS=("$STATE_DIR"/*)
[[ ${#MARKERS[@]} -gt 0 ]] || exit 0

WORKTREES=()
for marker in "${MARKERS[@]}"; do
  worktree="$(head -n 1 "$marker" 2> /dev/null || true)"
  if [[ -n "$worktree" && -d "$worktree" ]]; then
    WORKTREES+=("$worktree")
  else
    rm -f "$marker"
  fi
done
[[ ${#WORKTREES[@]} -gt 0 ]] || exit 0

refuse() {
  cat >&2 << MESSAGE
Blocked: $1.
$2 is in plan mode: plan, never change it nor post from it. Write the
plan outside the worktree and post it on its navette item. Only the
user's order to implement lifts it (plan-only off "$2").
MESSAGE
  exit 2
}

INPUT="$(cat)"

if ! command -v jq > /dev/null || ! jq -e . > /dev/null 2>&1 <<< "$INPUT"; then
  for worktree in "${WORKTREES[@]}"; do
    [[ "$INPUT" != *"$worktree"* ]] || refuse "the tool call could not be read (jq missing or invalid JSON) and names a worktree in plan mode" "$worktree"
  done
  exit 0
fi

field() {
  jq -r "$1 // empty" <<< "$INPUT"
}

canonical() {
  local path="$1" dir
  [[ -n "$path" ]] || return 0
  [[ "$path" == /* ]] || path="$CWD/$path"
  dir="$(dirname "$path")"
  while [[ ! -d "$dir" && "$dir" != "/" ]]; do
    path="$dir/$(basename "$path")"
    dir="$(dirname "$dir")"
  done
  printf '%s/%s\n' "$(cd "$dir" && pwd -P)" "${path#"$dir"/}"
}

marked_worktree_of() {
  local path="$1" worktree
  [[ -n "$path" ]] || return 1
  for worktree in "${WORKTREES[@]}"; do
    if [[ "$path" == "$worktree" || "$path" == "$worktree/"* ]]; then
      printf '%s\n' "$worktree"
      return 0
    fi
  done
  return 1
}

TOOL="$(field .tool_name)"
CWD="$(field .cwd)"
[[ -n "$CWD" && -d "$CWD" ]] && CWD="$(cd "$CWD" && pwd -P)"
SESSION_WORKTREE="$(marked_worktree_of "$CWD" || true)"

case "$TOOL" in
  Edit | MultiEdit | Write | NotebookEdit)
    target="$(canonical "$(field '.tool_input.file_path // .tool_input.notebook_path')")"
    if worktree="$(marked_worktree_of "$target")"; then
      refuse "$TOOL of $target" "$worktree"
    fi
    ;;
  Bash)
    command="$(field .tool_input.command)"
    if [[ "$command" =~ $WRITE_COMMAND ]]; then
      [[ -z "$SESSION_WORKTREE" ]] || refuse "this command commits, pushes or posts" "$SESSION_WORKTREE"
      for worktree in "${WORKTREES[@]}"; do
        [[ "$command" != *"$worktree"* ]] || refuse "this command commits, pushes or posts" "$worktree"
      done
    fi
    ;;
  mcp__*inear*__save_* | mcp__*inear*__create_* | mcp__*inear*__delete_*)
    [[ -z "$SESSION_WORKTREE" ]] || refuse "$TOOL writes to Linear" "$SESSION_WORKTREE"
    ;;
esac
exit 0
