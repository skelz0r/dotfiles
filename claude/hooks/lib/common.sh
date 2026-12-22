# shellcheck shell=bash
# shellcheck disable=SC2034
#
# Shared by the Claude Code hooks. Sourcing it drops the relative entries
# of PATH: with ./bin there, a visited repository would provide jq.
#

keep_absolute_path_entries() {
  local entry kept="" IFS=:
  set -f
  for entry in $PATH; do
    [[ "$entry" == /* ]] && kept+="${kept:+:}$entry"
  done
  set +f
  PATH="$kept"
}

keep_absolute_path_entries

HOOKS_LIBRARY="${BASH_SOURCE[0]%/*}"
END_OF_COMMAND=$'\036'
NEWLINE_IN_WORD=$'\037'

# Calls CALLBACK with the words of every simple command of COMMAND, from
# its program on, looking through shell keywords, assignments, bash -c,
# eval and launchers (timeout, env, ci-slot...). Behind a launcher the
# program is the first word matching the regex PROGRAMS. The words before
# the program are left in LEADING_WORDS. RUNS_A_SCRIPT turns true when a
# shell is given a file or its standard input, which are not looked into.
RUNS_A_SCRIPT=false
for_each_invocation() {
  local command="$1" programs="$2" callback="$3" parsed word words=()
  parsed="$(LC_ALL=C awk -f "$HOOKS_LIBRARY/shell-words.awk" <<< "$command")" || return 1
  while IFS= read -r word; do
    if [[ "$word" == "$END_OF_COMMAND" ]]; then
      visit_simple_command "$programs" "$callback" "${words[@]}"
      words=()
    else
      words+=("${word//$NEWLINE_IN_WORD/$'\n'}")
    fi
  done <<< "$parsed"
  return 0
}

visit_simple_command() {
  local programs="$1" callback="$2" index name launched=false
  shift 2
  local words=("$@")
  for ((index = 0; index < ${#words[@]}; index++)); do
    name="${words[index]##*/}"
    case "$name" in
      if|then|elif|else|do|while|until|'!'|'{'|time|coproc) continue ;;
      env|command|exec|sudo|doas|nice|ionice|gtime|xargs|timeout|gtimeout|nohup|caffeinate|stdbuf|setsid|flock)
        launched=true
        continue
        ;;
      ci-slot)
        launched=true
        while ((index + 1 < ${#words[@]})) && [[ "${words[index]}" != -- ]]; do index=$((index + 1)); done
        continue
        ;;
    esac
    [[ "${words[index]}" =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] && continue
    if [[ "$launched" == true && ! "$name" =~ ^($programs|bash|sh|zsh|dash|eval)$ ]]; then
      [[ "$name" =~ ^(echo|printf|grep|rg)$ ]] && return 0
      continue
    fi
    LEADING_WORDS=("${words[@]:0:index}")
    visit_program "$programs" "$callback" "${words[@]:index}"
    return 0
  done
  return 0
}

visit_program() {
  local programs="$1" callback="$2" index
  shift 2
  local words=("$@")
  case "${words[0]##*/}" in
    bash|sh|zsh|dash)
      for ((index = 1; index < ${#words[@]}; index++)); do
        [[ "${words[index]}" == -* ]] || break
        if [[ "${words[index]}" =~ ^-[a-zA-Z]*c[a-zA-Z]*$ ]]; then
          for_each_invocation "${words[index + 1]:-}" "$programs" "$callback"
          return
        fi
      done
      RUNS_A_SCRIPT=true
      ;;
    source|.) RUNS_A_SCRIPT=true ;;
    eval) for_each_invocation "${words[*]:1}" "$programs" "$callback" ;;
    *) "$callback" "${words[@]}" ;;
  esac
}
