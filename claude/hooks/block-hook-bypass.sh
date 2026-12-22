#!/usr/bin/env bash
#
# block-hook-bypass.sh - Claude Code PreToolUse hook refusing to skip
# the git hooks
#

set -euo pipefail
set -o errtrace

usage() {
  cat << USAGE
Usage: $(basename "$0") < hook-input.json

Claude Code PreToolUse hook. Reads the tool call as JSON on stdin and
exits 2, with the reason on stderr, when a Bash command would skip the
git hooks of ~/dotfiles/git-hooks: git push or git commit with
--no-verify, git commit -n, git -c core.hooksPath=...,
GIT_CONFIG_KEY_<n>=core.hooksPath or git config core.hooksPath <value>.
It looks inside loops and conditions, \$(...), bash -c, eval and behind
launchers (timeout, env, nice, sudo, xargs, nohup, ci-slot...). Quoted
text and heredoc bodies (a commit message) are not taken for options.

It catches a slip, not an attacker. Let through: a script file or a
heredoc given to a shell, find -exec, ssh, git submodule foreach, a git
alias, --config-env, an option held in a variable, and --no-verify of
git merge, rebase or am.

Options:
  -h, --help    Show this help message
USAGE
  exit 0
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && usage

LIBRARY="${BASH_SOURCE[0]%/*}/lib/common.sh"
# shellcheck source=lib/common.sh
source "$LIBRARY" || { echo "Blocked: $LIBRARY is missing, so the tool call could not be checked" >&2; exit 2; }

HOOKS_PATH_KEY='^core\.[hH][oO][oO][kK][sS][pP][aA][tT][hH]'

refuse() {
  trap - ERR
  set +e
  cat >&2 << MESSAGE
Blocked: $1.
The git hooks enforce the rules of the Checks table in CLAUDE.md: a
refusal means fix the cause. A push refused because the branch
requires a pull request goes to a feature branch and a pull request.
Only the user bypasses a hook, by running the command themselves.
MESSAGE
  exit 2
}

trap 'refuse "the hook itself failed, so the tool call could not be checked"' ERR

commit_short_flags_skip_hooks() {
  local cluster="${1#-}" index character
  for ((index = 0; index < ${#cluster}; index++)); do
    character="${cluster:index:1}"
    [[ "$character" == n ]] && return 0
    [[ "$character" == [mFCct] ]] && return 1
  done
  return 1
}

check_git_invocation() {
  local words=("$@") index=1 subcommand="" word
  while ((index < ${#words[@]})); do
    word="${words[index]}"
    case "$word" in
      -c)
        [[ "${words[index + 1]:-}" =~ $HOOKS_PATH_KEY= ]] &&
          refuse "git -c core.hooksPath skips the git hooks"
        index=$((index + 2))
        ;;
      -C|--git-dir|--work-tree|--namespace|--exec-path) index=$((index + 2)) ;;
      -*) index=$((index + 1)) ;;
      *) subcommand="$word"; index=$((index + 1)); break ;;
    esac
  done
  local arguments=("${words[@]:index}")
  case "$subcommand" in
    push) check_options push "${arguments[@]+"${arguments[@]}"}" ;;
    commit) check_options commit "${arguments[@]+"${arguments[@]}"}" ;;
    config)
      for ((index = 0; index < ${#arguments[@]}; index++)); do
        if [[ "${arguments[index]}" =~ $HOOKS_PATH_KEY$ && -n "${arguments[index + 1]:-}" ]]; then
          refuse "git config core.hooksPath replaces the git hooks"
        fi
        [[ "${arguments[index]}" == --unset* && "${arguments[index + 1]:-}" =~ $HOOKS_PATH_KEY$ ]] &&
          refuse "git config --unset core.hooksPath disables the git hooks"
      done
      ;;
  esac
  return 0
}

check_options() {
  local subcommand="$1" index word
  shift
  local arguments=("$@")
  for ((index = 0; index < ${#arguments[@]}; index++)); do
    word="${arguments[index]}"
    [[ "$word" == -- ]] && return 0
    case "$word" in
      --no-v*) refuse "git $subcommand $word skips the git hooks" ;;
    esac
    [[ "$subcommand" == commit ]] || continue
    case "$word" in
      -m|-F|-C|-c|-t|--message|--file|--reuse-message|--reedit-message|--template|--author|--date|--cleanup|--fixup|--squash|--trailer)
        index=$((index + 1))
        ;;
      --*) ;;
      -?*) commit_short_flags_skip_hooks "$word" && refuse "git commit $word skips the git hooks (-n is --no-verify)" ;;
    esac
  done
  return 0
}

check_invocation() {
  local word
  for word in ${LEADING_WORDS[@]+"${LEADING_WORDS[@]}"} "$@"; do
    [[ "$word" == GIT_CONFIG_KEY_* && "${word#*=}" =~ $HOOKS_PATH_KEY$ ]] &&
      refuse "${word%%=*} set to core.hooksPath skips the git hooks"
  done
  case "$1" in
    git|*/git) check_git_invocation "$@" ;;
  esac
  return 0
}

command -v jq > /dev/null || refuse "jq is missing (brew install jq), so the tool call could not be checked"

INPUT="$(cat)"
TOOL="$(jq -r '.tool_name // empty' <<< "$INPUT")" ||
  refuse "the hook input is not valid JSON, so the tool call could not be checked"
[[ "$TOOL" == Bash ]] || exit 0
COMMAND="$(jq -r '.tool_input.command // empty' <<< "$INPUT")"
for_each_invocation "$COMMAND" git check_invocation
exit 0
