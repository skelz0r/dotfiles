#!/usr/bin/env bash
#
# block-navette-info-handback.sh - Claude Code Stop hook refusing to hand
# back on a non-empty « Needs you » while the session's navette item
# still shows « En cours »
#

set -euo pipefail

usage() {
  cat << USAGE
Usage: $(basename "$0") < hook-input.json

Claude Code Stop hook. Exits 2 with the reason on stderr when all hold:
  - the last assistant message has a « Needs you » line whose value
    is not « rien », « nothing », « none » nor « aucun »;
  - the transcript shows a navette post or ask of this session with a
    --key (posts made for another session, under env -u HERDR_PANE_ID,
    are left out), the last one being the session's item;
  - navette items --json --key gives that item the status info.
Lets the turn end in every other case: stop_hook_active set, no key,
navette missing, failing or slow, any other status. It reminds once:
the turn after the reminder always ends.

Options:
  -h, --help    Show this help message
USAGE
  exit 0
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && usage

# shellcheck source=lib/common.sh
source "${BASH_SOURCE[0]%/*}/lib/common.sh" || exit 0

INPUT="$(cat)"

field() {
  jq -r "$1 // empty" <<< "$INPUT" 2> /dev/null || true
}

[[ "$(field .stop_hook_active)" == "true" ]] && exit 0

needs_you_value() {
  awk '
    found && value == "" && NF { value = $0; next }
    tolower($0) ~ /needs you/ && $0 ~ /\*\*/ {
      line = $0
      sub(/.*[Nn][Ee][Ee][Dd][Ss] [Yy][Oo][Uu][[:space:]]*:?[[:space:]]*\*\*[[:space:]]*:?[[:space:]]*/, "", line)
      found = 1
      value = line
    }
    END { print value }
  '
}

value="$(field .last_assistant_message | needs_you_value)"
value="$(sed -E 's/^[[:space:]*_-]+//' <<< "$value")"
[[ -n "$value" ]] || exit 0
shopt -s nocasematch
[[ "$value" =~ ^(rien|nothing|none|aucun|n/a)([^[:alpha:]]|$) ]] && exit 0
shopt -u nocasematch

transcript="$(field .transcript_path)"
[[ -n "$transcript" && -r "$transcript" ]] || exit 0

session_key() {
  jq -rn '
    def unquote: sub("^[\"\u0027]"; "") | sub("[\"\u0027]$"; "");
    def value_of($vars): if test("^\\$\\{?[A-Za-z_][A-Za-z0-9_]*\\}?$")
      then $vars[(gsub("[${}]"; ""))] // null else . end;
    reduce (inputs | select(.type == "assistant") | .message.content[]?
            | select(.type == "tool_use" and .name == "Bash") | .input.command // empty) as $command
      ({vars: {}, key: null};
       .vars += ([$command | scan("(?:^|[\\s;&(])([A-Za-z_][A-Za-z0-9_]*)=(\"[^\"]*\"|\u0027[^\u0027]*\u0027|[^\\s;&|]+)")]
                 | map({key: .[0], value: (.[1] | unquote)}) | from_entries)
       | if ($command | test("navette\\s+(post|ask)\\b")) and ($command | test("-u\\s+HERDR_PANE_ID") | not)
         then (.vars as $vars
               | ([$command | scan("--key[=\\s]+(\"[^\"]+\"|\u0027[^\u0027]+\u0027|[^\\s;&|]+)")] | last) as $match
               | if $match then .key = (($match[0] | unquote | value_of($vars)) // .key) else . end)
         else . end)
    | .key // empty
  ' "$transcript" 2> /dev/null || true
}

key="$(session_key)"
[[ -n "$key" ]] || exit 0
command -v navette > /dev/null 2>&1 || exit 0

status="$(navette items --json --key "$key" 2> /dev/null | jq -r '.[0].status // empty' 2> /dev/null || true)"
[[ "$status" == "info" ]] || exit 0

cat >&2 << MESSAGE
Blocked: your message ends on « Needs you : $value », but the navette
item $key is still info (« En cours »): the inbox shows the work
running while it waits for the user. Move it before handing back
(navette-inbox, « Before handing back »):
  - a question or a decision: navette ask --key "$key";
  - design decisions to settle before implementing, a grilling recap
    to validate: navette post --key "$key" --status waiting
    --template plan --fields -, with their questions;
  - an action on something to open (review, merge, deploy): navette
    post --key "$key" --status waiting, what is expected in the first
    line, the link and an --option per likely order.
If nothing is expected from the user after all, end with
« Needs you : rien ».
MESSAGE
exit 2
