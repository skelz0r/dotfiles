#!/usr/bin/env bash
# Run a targeted Codex review. Read-only: Codex may read and run git, never write.
#
# Usage: codex-review.sh [--runs N] <prompt-file> [effort] [model]
#   --runs N     thorough mode: up to N fresh Codex runs (default 1), each told
#                what the earlier ones reported and asked for something else;
#                stops at the first run that reports nothing new
#   prompt-file  path to the review prompt (see references/prompt-template.md)
#   effort       low | medium | high | xhigh   (default: xhigh)
#   model        default: gpt-6.3-astra
set -euo pipefail

usage() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
}

RUNS=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --runs) RUNS=${2:?--runs needs a number}; shift 2 ;;
    --runs=*) RUNS=${1#--runs=}; shift ;;
    *) break ;;
  esac
done

PROMPT_FILE=${1:?usage: codex-review.sh [--runs N] <prompt-file> [effort] [model]}
EFFORT=${2:-xhigh}
MODEL=${3:-gpt-6.3-astra}

[[ "$RUNS" =~ ^[1-9][0-9]*$ ]] || { echo "--runs takes a positive number, got: $RUNS" >&2; exit 1; }

OWN_ROOT=$(git -C "$(dirname "$(readlink -f "$0")")" rev-parse --show-toplevel 2>/dev/null || true)
CURRENT_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || true)
if [[ -n "$OWN_ROOT" && "$OWN_ROOT" == "$CURRENT_ROOT" ]]; then
  echo "run from the reviewed project, not from $OWN_ROOT that holds this script" >&2
  exit 1
fi

[[ -r "$PROMPT_FILE" ]] || { echo "prompt file not readable: $PROMPT_FILE" >&2; exit 1; }
[[ -s "$PROMPT_FILE" ]] || { echo "prompt file is empty: $PROMPT_FILE (write it before launching, not in the same background command)" >&2; exit 1; }

if [[ "$RUNS" -gt 1 ]] && ! grep -q 'FINDING:' "$PROMPT_FILE"; then
  echo "--runs needs the prompt to ask for one FINDING: line per defect (see the template), to tell the runs apart" >&2
  exit 1
fi

run_codex() {
  local prompt=$1 report=$2
  codex exec \
    --ephemeral \
    --sandbox read-only \
    -c model="$MODEL" \
    -c model_reasoning_effort="$EFFORT" \
    -o "$report" \
    - < "$prompt"
}

finding_lines() {
  grep -E '^[[:space:]]*([-*][[:space:]]*)?`?FINDING:' "$1" \
    | sed -E 's/^[[:space:]]*([-*][[:space:]]*)?`?FINDING:[[:space:]]*`?//; s/`[[:space:]]*$//' || true
}

finding_key() {
  local line=$1 location
  location=$(printf '%s' "${line%%|*}" | tr -d '` ' | tr '[:upper:]' '[:lower:]')
  if [[ "$location" =~ :[0-9]+ ]]; then
    printf 'at:%s\n' "$location"
  else
    printf 'title:%s\n' "$(printf '%s' "${line#*|}" | tr '[:upper:]' '[:lower:]' | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//')"
  fi
}

write_followup_prompt() {
  local target=$1 known=$2
  cat "$PROMPT_FILE" > "$target"
  cat >> "$target" <<EOF

Earlier runs of this same review, each in a fresh session, already reported the defects below.
Do not report them again, nor the same defect at another listed location. Look for what they
missed: other files, other paths through the code, the focus items they covered least. If
nothing else real remains, write no FINDING: line and say so: an empty report is the expected
outcome then, not a failure.

$(sed 's/^/- /' "$known")
EOF
}

if [[ "$RUNS" -eq 1 ]]; then
  exec codex exec \
    --sandbox read-only \
    -c model="$MODEL" \
    -c model_reasoning_effort="$EFFORT" \
    - < "$PROMPT_FILE"
fi

TMPDIR=${TMPDIR:-/tmp}
WORK_DIR=$(mktemp -d "${TMPDIR%/}/codex-review.XXXXXX")
KNOWN="$WORK_DIR/known.txt"
KEYS="$WORK_DIR/keys.txt"
: > "$KNOWN"
: > "$KEYS"
COMPLETED=0

for (( run = 1; run <= RUNS; run++ )); do
  prompt="$WORK_DIR/prompt-$run.txt"
  report="$WORK_DIR/report-$run.md"
  if [[ "$run" -eq 1 ]]; then
    cp "$PROMPT_FILE" "$prompt"
  else
    write_followup_prompt "$prompt" "$KNOWN"
  fi
  echo "=== codex-review run $run/$RUNS (effort $EFFORT) ==="
  if ! run_codex "$prompt" "$report"; then
    echo "run $run failed: codex exec exited non-zero, reports so far in $WORK_DIR" >&2
    exit 1
  fi
  if [[ ! -s "$report" ]]; then
    echo "run $run wrote no report, reports so far in $WORK_DIR" >&2
    exit 1
  fi
  COMPLETED=$run
  new=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    key=$(finding_key "$line")
    if ! grep -qxF "$key" "$KEYS"; then
      printf '%s\n' "$key" >> "$KEYS"
      printf '%s (run %s)\n' "$line" "$run" >> "$KNOWN"
      new=$((new + 1))
    fi
  done < <(finding_lines "$report")
  if [[ "$new" -eq 0 ]] && grep -q 'FINDING:' "$report" && [[ -z "$(finding_lines "$report")" ]]; then
    echo "run $run wrote FINDING: in a form this script cannot read, see $report" >&2
    exit 1
  fi
  echo "=== run $run: $new new finding(s) ==="
  [[ "$new" -gt 0 ]] || break
done

echo
echo "=== codex-review: $COMPLETED run(s), reports in $WORK_DIR ==="
for (( run = 1; run <= COMPLETED; run++ )); do
  echo
  echo "--- report of run $run ---"
  cat "$WORK_DIR/report-$run.md"
done
echo
echo "--- all findings, deduplicated by file:line ---"
if [[ -s "$KNOWN" ]]; then
  cat "$KNOWN"
else
  echo "none"
fi
