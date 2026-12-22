#!/usr/bin/env bash
#
# block-secrets.sh - Claude Code PreToolUse hook refusing to read secrets
# and personal data
#

set -euo pipefail
set -o errtrace

usage() {
  cat << USAGE
Usage: $(basename "$0") < hook-input.json

Claude Code PreToolUse hook. Reads the tool call as JSON on stdin and
exits 2, with the reason on stderr, when it would read a path under a
secrets/ or pii/ directory (Read, Grep, Glob, Bash) or run git-crypt
unlock or git-crypt export-key. Writing under secrets/ or pii/ stays
allowed: Write tool, shell redirections, mkdir, touch and git add.

A directory named without a trailing / and followed by other arguments
is refused when the program reads directories: grep, rg, ag, ack, fd,
find, ls, tree, cp, mv, rsync, scp, tar, zip, diff, ask-local, and git
diff, show, log, grep, blame or archive after --. A search pattern, an
excluded path and the destination of a copy are not reads. Let through:
a recursive search from a parent directory, a glob (pi?/), a path held
in a variable, a script that reads by itself.

Options:
  -h, --help    Show this help message
USAGE
  exit 0
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && usage

LIBRARY="${BASH_SOURCE[0]%/*}/lib/common.sh"
# shellcheck source=lib/common.sh
source "$LIBRARY" || { echo "Blocked: $LIBRARY is missing, so the tool call could not be checked" >&2; exit 2; }

PROTECTED_DIRECTORIES=(secrets pii)
QUOTE="[\"']"
END_OF_WORD='([[:space:]]|$|[;|&)<>])'
GIT_CRYPT_KEY="git[-[:space:]]+crypt${QUOTE}?[[:space:]]+${QUOTE}?(unlock|export-key)"
REDIRECTION="[0-9]*>[>|]?[[:space:]]*(\"[^\"]*\"|'[^']*'|[^[:space:];|&<>]+)"

refuse() {
  local reason="$1" directory="${2:-}"
  trap - ERR
  set +e
  echo "Blocked: $reason." >&2
  case "$directory" in
    secrets) cat >&2 << MESSAGE
Files under a secrets/ directory are never read, by any means, and the
git-crypt key is never revealed. Treat their contents as unknown.
To scaffold a file there, use the Write tool or a shell redirection.
MESSAGE
      ;;
    pii) cat >&2 << MESSAGE
Files under a pii/ directory hold personal data (production rows,
emails, IPs, exports) and never enter the conversation, by any means,
ask-local included: its answer would bring the rows back. Write there
with a shell redirection or the Write tool, read only aggregates
(count, group by, no identifying column), and ask the user to run
ask-local on the file themselves, in another tab.
MESSAGE
      ;;
  esac
  [[ -n "$directory" ]] && cat >&2 << MESSAGE
If $directory/ only appears in text (a commit message), write that text
to a file and pass it by path (git commit -F <file>).
MESSAGE
  exit 2
}

trap 'refuse "the hook itself failed, so the tool call could not be checked"' ERR

write_forms_removed() {
  sed -E \
    -e 's/<>/</g' \
    -e "s/$REDIRECTION//g" \
    -e 's/(^[[:space:]]*|[;|&(][[:space:]]*)(mkdir|touch|git[[:space:]]+add)([^;|&)]*)/\1/g'
}

embedded_reads() {
  grep -oE '[$][(][^)]*[)]|`[^`]*`|<>?[[:space:]]*[^[:space:];|&<>]+' || [[ $? -eq 1 ]]
}

check_paths() {
  local tool="$1" value directory
  shift
  for value in "$@"; do
    for directory in "${PROTECTED_DIRECTORIES[@]}"; do
      [[ "$value" =~ (^|/)$directory(/|$) ]] && refuse "$tool on $value, under a $directory/ directory" "$directory"
    done
  done
  return 0
}

check_command() {
  local command="$1" stripped embedded directory in_command quoted_word match_status
  [[ "$command" =~ $GIT_CRYPT_KEY ]] && refuse "git-crypt ${BASH_REMATCH[1]} reveals the git-crypt key" secrets
  stripped="$(write_forms_removed <<< "$command")"
  embedded="$(embedded_reads <<< "$command")"
  for directory in "${PROTECTED_DIRECTORIES[@]}"; do
    in_command="(^|[^[:alnum:]_.-])$directory(${QUOTE}*/|[[:space:]]*\$|[[:space:]]*[;|&)<>])"
    quoted_word="(^|[[:space:]=(])${QUOTE}([^\"']*/)?$directory${QUOTE}${END_OF_WORD}"
    match_status=0
    grep -Eq -e "$in_command" -e "$quoted_word" <<< "$stripped"$'\n'"$embedded" || match_status=$?
    case "$match_status" in
      0) refuse "this command reads a path under a $directory/ directory" "$directory" ;;
      1) ;;
      *) refuse "the hook itself failed, so the tool call could not be checked" ;;
    esac
  done
  return 0
}

options_with_a_value() {
  case "$1" in
    grep|egrep|fgrep|zgrep) echo "-A -B -C -m -d -D --include --exclude --exclude-dir --exclude-from --label" ;;
    rg) echo "-A -B -C -m -g -t -T -d -j -M -r -E --glob --iglob --type --type-not --replace --max-depth --max-count --context --sort --ignore-file" ;;
    ag|ack) echo "-A -B -C -m -G --ignore --ignore-dir --depth" ;;
    fd) echo "-e -E -t -d -j -c --extension --exclude --type --max-depth" ;;
    ls|eza|exa|tree) echo "-I -P -L -o --ignore --hide --ignore-glob" ;;
    rsync) echo "-e -f --rsh --filter --exclude --include --exclude-from --include-from" ;;
    tar|bsdtar|gtar) echo "-X -T --exclude --exclude-from --files-from" ;;
    diff) echo "-x -I -U --exclude" ;;
  esac
}

refuse_protected_operand() {
  local directory
  for directory in "${PROTECTED_DIRECTORIES[@]}"; do
    [[ "$1" =~ ^([^!:].*/|/)?$directory$ ]] &&
      refuse "this command reads a path under a $directory/ directory" "$directory"
  done
  return 0
}

check_invocation() {
  local program="${1##*/}" index=1 word operands=() valued
  local takes_pattern=false copies=false archives=false creates=false options_ended=false
  local words=("$@")
  case "$program" in
    grep|egrep|fgrep|zgrep|rg|ag|ack|fd|ask-local) takes_pattern=true ;;
    cp|mv|rsync|scp|ditto) copies=true ;;
    tar|bsdtar|gtar) archives=true ;;
    find|ls|eza|exa|tree|zip|diff) ;;
    git)
      while ((index < ${#words[@]})) && [[ "${words[index]}" == -* ]]; do
        [[ "${words[index]}" == -[cC] ]] && index=$((index + 1))
        index=$((index + 1))
      done
      [[ "${words[index]:-}" =~ ^(diff|show|log|grep|blame|archive)$ ]] || return 0
      while ((index < ${#words[@]})) && [[ "${words[index]}" != -- ]]; do index=$((index + 1)); done
      ;;
    *) return 0 ;;
  esac
  valued=" $(options_with_a_value "$program") "
  [[ "$archives" == true && "${words[1]:-}" =~ ^[a-zA-Z]*c[a-zA-Z]*$ ]] && creates=true
  for ((; index < ${#words[@]}; index++)); do
    word="${words[index]}"
    if [[ "$options_ended" == false && "$word" == -?* ]]; then
      case "$program:$word" in
        *:--) options_ended=true; continue ;;
        find:-[HLPEXdsx]) continue ;;
        find:*|zip:-x|fd:-[xX]|fd:--exec*) break ;;
        rg:--files|*grep:--regexp=*|rg:--regexp=*|*grep:--file=*|rg:--file=*) takes_pattern=false; continue ;;
        *grep:--regexp|rg:--regexp|*grep:--file|rg:--file) takes_pattern=false; index=$((index + 1)); continue ;;
        cp:-t|mv:-t|cp:--target-directory*|mv:--target-directory*)
          copies=false
          [[ "$word" == *=* ]] || index=$((index + 1))
          continue
          ;;
        *tar:--create) creates=true; continue ;;
      esac
      [[ "$archives" == true && "$word" =~ ^-[a-zA-Z]*c[a-zA-Z]*$ ]] && creates=true
      if [[ "$program" =~ ^([efz]?grep|rg)$ && "$word" =~ ^-[a-zA-Z]*[ef]$ ]]; then
        takes_pattern=false
        index=$((index + 1))
      elif [[ "$valued" == *" $word "* || ( "$program" =~ ^([efz]?grep|rg|ag|ack)$ && "$word" =~ ^-[a-zA-Z]+[ABCm]$ ) ]]; then
        index=$((index + 1))
      fi
      continue
    fi
    [[ "$program" == find && "$word" == [\(!]* ]] && break
    if [[ "$takes_pattern" == true ]]; then
      takes_pattern=false
      continue
    fi
    operands+=("$word")
  done
  [[ "$archives" == true && "$creates" == false ]] && return 0
  [[ "$copies" == true && ${#operands[@]} -gt 0 ]] && unset "operands[${#operands[@]}-1]"
  for word in ${operands[@]+"${operands[@]}"}; do
    refuse_protected_operand "$word"
  done
  return 0
}

DIRECTORY_READERS="[efz]?grep|rg|ag|ack|fd|ask-local|cp|mv|rsync|scp|ditto|tar|bsdtar|gtar|find|ls|eza|exa|tree|zip|diff|git"

command -v jq > /dev/null || refuse "jq is missing (brew install jq), so the tool call could not be checked"

INPUT="$(cat)"
field() {
  jq -r "$1 // empty" <<< "$INPUT" || refuse "the hook input is not valid JSON, so the tool call could not be checked"
}

TOOL="$(field .tool_name)"
case "$TOOL" in
  Read)
    FILE_PATH="$(field .tool_input.file_path)"
    check_paths "$TOOL" "$FILE_PATH"
    ;;
  Grep)
    SEARCH_PATH="$(field .tool_input.path)"
    SEARCH_GLOB="$(field .tool_input.glob)"
    check_paths "$TOOL" "$SEARCH_PATH" "$SEARCH_GLOB"
    ;;
  Glob)
    SEARCH_PATH="$(field .tool_input.path)"
    SEARCH_PATTERN="$(field .tool_input.pattern)"
    check_paths "$TOOL" "$SEARCH_PATH" "$SEARCH_PATTERN"
    ;;
  Bash)
    COMMAND="$(field .tool_input.command)"
    check_command "$COMMAND"
    if [[ "$COMMAND" == *secrets* || "$COMMAND" == *pii* ]]; then
      for_each_invocation "$COMMAND" "$DIRECTORY_READERS" check_invocation
    fi
    ;;
esac
exit 0
