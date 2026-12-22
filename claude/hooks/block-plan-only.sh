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
    git commit, push, merge, rebase, cherry-pick, revert or am; gh pr,
    issue, release, label, gist, repo, project, discussion, secret or
    variable with anything but a read (list, view, diff, checks...);
    gh api with a write method, with fields and no method (a POST), or
    with a GraphQL mutation;
  - from a session whose cwd is under it: Linear MCP tools, except those
    named as a read (Get*, List*, Search*, Retrieve*, Query*...).
Commands are also read inside loops, \$(...), bash -c and behind
launchers (timeout, ci-slot...), and in a script the same command writes
by heredoc and runs. Let through: files changed by a shell command
(sed -i, >), git stash, reset or tag, gh run and gh workflow, a script
written earlier, a GraphQL query read from a file.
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
WRITE_IN_A_SCRIPT='(^|[;&|(`[:space:]])(git([[:space:]]+-[cC][[:space:]]+[^[:space:]]+)*[[:space:]]+(commit|push|merge|rebase|cherry-pick|revert|am)|gh[[:space:]]+(pr[[:space:]]+(create|merge|comment|review|edit|close|reopen|ready)|issue[[:space:]]+(create|comment|close|reopen|edit)|release[[:space:]]+create|api[[:space:]].*(-X|--method)[[:space:]]*(POST|PATCH|PUT|DELETE)))([[:space:]]|$|[;&|)])'
LINEAR_READ='^((Get|List|Search|Retrieve|Describe|Query|Read|Aggregate|Check|View|Extract|Suggest)([A-Z].*)?|(get|list|search|retrieve|describe|query|read|aggregate|check|view|extract|suggest)([_-].*)?|authenticate|complete_authentication)$'
GRAPHQL_MUTATION='(^|[^[:alnum:]_])mutation[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)?[[:space:]]*[({]'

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

git_writes() {
  local index=1
  local words=("$@")
  while ((index < ${#words[@]})); do
    case "${words[index]}" in
      -c|-C|--git-dir|--work-tree|--namespace|--exec-path|--config-env) index=$((index + 2)) ;;
      -*) index=$((index + 1)) ;;
      commit|push|merge|rebase|cherry-pick|revert|am) return 0 ;;
      *) return 1 ;;
    esac
  done
  return 1
}

gh_api_writes() {
  local index method="" has_fields=false
  local words=("$@")
  for ((index = 0; index < ${#words[@]}; index++)); do
    case "${words[index]}" in
      -X|--method) index=$((index + 1)); method="${words[index]:-}" ;;
      --method=*) method="${words[index]#*=}" ;;
      -X*) method="${words[index]#-X}" ;;
      -H|--header|-q|--jq|-t|--template|-p|--preview|--cache|--hostname) index=$((index + 1)) ;;
      -f*|-F*|--field|--field=*|--raw-field|--raw-field=*|--input|--input=*) has_fields=true ;;
      graphql) [[ "$COMMAND" =~ $GRAPHQL_MUTATION ]]; return ;;
    esac
  done
  case "$method" in
    [gG][eE][tT]|[hH][eE][aA][dD]) return 1 ;;
    "") [[ "$has_fields" == true ]] ;;
    *) return 0 ;;
  esac
}

gh_writes() {
  local index=1 group=""
  local words=("$@")
  while ((index < ${#words[@]})); do
    case "${words[index]}" in
      -R|--repo) index=$((index + 1)) ;;
      -*) ;;
      api)
        [[ -n "$group" ]] || { gh_api_writes "${words[@]:index + 1}"; return; }
        return 0
        ;;
      *)
        if [[ -z "$group" ]]; then
          group="${words[index]}"
          [[ "$group" =~ ^(pr|issue|release|label|gist|repo|project|discussion|secret|variable)$ ]] || return 1
        else
          [[ ! "${words[index]}" =~ ^(list|ls|view|status|diff|checks|checkout|co|clone|download|get|verify|verify-asset|set-default|item-list|field-list)$ ]]
          return
        fi
        ;;
    esac
    index=$((index + 1))
  done
  return 1
}

COMMAND_WRITES=false
note_write() {
  case "${1##*/}" in
    git) if git_writes "$@"; then COMMAND_WRITES=true; fi ;;
    gh) if gh_writes "$@"; then COMMAND_WRITES=true; fi ;;
  esac
  return 0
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
    COMMAND="$(field .tool_input.command)"
    for_each_invocation "$COMMAND" "git|gh" note_write || COMMAND_WRITES=true
    [[ "$RUNS_A_SCRIPT" == true && "$COMMAND" == *"<<"* && "$COMMAND" =~ $WRITE_IN_A_SCRIPT ]] && COMMAND_WRITES=true
    if [[ "$COMMAND_WRITES" == true ]]; then
      [[ -z "$SESSION_WORKTREE" ]] || refuse "this command commits, pushes or posts" "$SESSION_WORKTREE"
      for worktree in "${WORKTREES[@]}"; do
        [[ "$COMMAND" != *"$worktree"* ]] || refuse "this command commits, pushes or posts" "$worktree"
      done
    fi
    ;;
  mcp__*inear*__*)
    [[ -z "$SESSION_WORKTREE" || "${TOOL##*__}" =~ $LINEAR_READ ]] ||
      refuse "$TOOL is not known to only read Linear" "$SESSION_WORKTREE"
    ;;
esac
exit 0
