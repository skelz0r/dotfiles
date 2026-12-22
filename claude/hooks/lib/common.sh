# shellcheck shell=bash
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
