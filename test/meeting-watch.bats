#!/usr/bin/env bats
#
# meeting-watch (ags precheck of the meeting triage) on synthetic exports:
# what is listed for a run, what is renamed, what is left alone.
#

load helpers

setup() {
  setup_sandbox
  export MEETING_WATCH_DIR="$BATS_TEST_TMPDIR/meetings"
  export AGS_JOB_STATE_DIR="$BATS_TEST_TMPDIR/job-state"
  export AGS_STAGED_STATE_DIR="$BATS_TEST_TMPDIR/staged"
  mkdir -p "$MEETING_WATCH_DIR" "$AGS_JOB_STATE_DIR" "$AGS_STAGED_STATE_DIR"
  MEETINGS="$(cd "$MEETING_WATCH_DIR" && pwd -P)"
}

meeting() {
  local name="$1" date="$2" duration="${3:-42m 10s}" notes="${4:-notes}" transcript="${5-You: on livre vendredi.}"
  {
    echo "# Weekly"
    echo
    echo "**Date:** $date"
    echo "**Duration:** $duration"
    if [[ -z "$transcript" ]]; then echo "**Words:** 0"; else echo "**Words:** 812"; fi
    echo "**Template:** Meeting"
    echo
    echo "---"
    echo
    if [[ "$notes" == "notes" ]]; then
      echo "## Summary"
      echo
      echo "The team agreed on a delivery date."
      echo
      echo "---"
      echo
    fi
    echo "## Raw Transcript"
    echo
    echo "$transcript"
    echo
    echo "---"
    echo
    echo "![screen](data:image/png;base64,iVBORw0KGgo)"
  } > "$MEETING_WATCH_DIR/$name"
}

precheck() {
  rm -rf "$AGS_STAGED_STATE_DIR" && mkdir -p "$AGS_STAGED_STATE_DIR"
  "$REPO_ROOT/bin/meeting-watch"
}

promote() {
  local entry
  for entry in "$AGS_STAGED_STATE_DIR"/*; do
    [[ -e "$entry" ]] || continue
    mv "$entry" "$AGS_JOB_STATE_DIR/"
  done
}

run_job() {
  run precheck
  [[ "$status" -le 1 ]] && promote
  return 0
}

files() {
  (cd "$MEETING_WATCH_DIR" && ls -A | tr '\n' ' ')
}

start_watching() {
  run_job
  assert_equal "$status" 1
}

@test "the first run records the meetings already there and lists none" {
  meeting 2026-01-05-weekly.md "5 Jan 2026 at 10:00"
  run_job
  assert_equal "$status" 1
  assert_contains "$output" "first run: 1 meetings recorded"
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-05-weekly.md "
}

@test "a new meeting with notes is listed once, with its metadata and no content" {
  start_watching
  meeting 2026-01-06-google-meet.md "6 Jan 2026 at 14:30" "1h 5m"
  run_job
  assert_equal "$status" 0
  assert_equal "$output" "new	$MEETINGS/2026-01-06-google-meet.md	6 Jan 2026 at 14:30	1h 5m	812"
  run_job
  assert_equal "$status" 1
}

@test "a meeting renamed by the triage is never listed again" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  assert_equal "$status" 0
  "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-06-brave.md" acme delivery-date
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-06-acme-delivery-date.md "
  assert_equal "$(cut -f2 "$AGS_JOB_STATE_DIR/known")" "2026-01-06-acme-delivery-date.md"
}

@test "another export of a renamed meeting is set aside under its known name, without a run" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  mv "$MEETING_WATCH_DIR/2026-01-06-brave.md" "$MEETING_WATCH_DIR/2026-01-06-acme-delivery-date.md"
  run_job
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  assert_equal "$status" 1
  assert_contains "$output" "reexport 2026-01-06-brave.md -> 2026-01-06-acme-delivery-date-reexport.md"
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-06-acme-delivery-date-reexport-2.md 2026-01-06-acme-delivery-date-reexport.md 2026-01-06-acme-delivery-date.md "
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-06-acme-delivery-date-reexport-2.md 2026-01-06-acme-delivery-date-reexport.md 2026-01-06-acme-delivery-date.md "
}

@test "a re-export under the old name, before the next run sees the rename, leaves the renamed meeting alone" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-06-brave.md" acme delivery-date
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-06-acme-delivery-date-reexport.md 2026-01-06-acme-delivery-date.md "
}

@test "a file without a Date line is reported once" {
  start_watching
  echo "# Notes" > "$MEETING_WATCH_DIR/todo.md"
  run_job
  assert_equal "$status" 0
  assert_equal "$output" "undated	$MEETINGS/todo.md"
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "todo.md "
}

@test "two meetings with the same title but another date are two meetings" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 10:00"
  meeting 2026-01-06-brave-2.md "6 Jan 2026 at 16:00"
  run_job
  assert_equal "$status" 0
  assert_equal "$(printf '%s\n' "$output" | cut -f2 | xargs -n 1 basename | tr '\n' ' ')" "2026-01-06-brave-2.md 2026-01-06-brave.md "
}

@test "a meeting with an empty transcript is renamed -vide and never listed" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30" "0m 12s" bare ""
  run_job
  assert_equal "$status" 1
  assert_contains "$output" "empty 2026-01-06-brave.md -> 2026-01-06-brave-vide.md"
  run_job
  assert_equal "$status" 1
  assert_equal "$(files)" "2026-01-06-brave-vide.md "
}

@test "a meeting without notes waits 24 hours for them, then is listed without" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30" "30m" bare
  run_job
  assert_equal "$status" 1
  assert_contains "$output" "1 waiting for notes"
  touch -t 202601050000 "$MEETING_WATCH_DIR/2026-01-06-brave.md"
  run_job
  assert_equal "$status" 0
  assert_equal "$(printf '%s\n' "$output" | cut -f1)" "no-summary"
}

@test "notes exported later for a meeting first seen without them are listed for the triage" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30" "30m" bare
  touch -t 202601050000 "$MEETING_WATCH_DIR/2026-01-06-brave.md"
  run_job
  mv "$MEETING_WATCH_DIR/2026-01-06-brave.md" "$MEETING_WATCH_DIR/2026-01-06-acme-delivery-date.md"
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30" "30m" notes
  run_job
  assert_equal "$status" 0
  assert_equal "$output" "resummary	$MEETINGS/2026-01-06-acme-delivery-date-resume.md	6 Jan 2026 at 14:30	30m	812"
  run_job
  assert_equal "$status" 1
}

@test "a sync conflict copy is reported once, sync temporary files are ignored" {
  start_watching
  meeting "2026-01-06-acme.sync-conflict-20260106-101010-ABCDEF.md" "6 Jan 2026 at 14:30"
  meeting ".syncthing.2026-01-07-brave.md.tmp" "7 Jan 2026 at 14:30"
  run_job
  assert_equal "$status" 0
  assert_equal "$output" "conflict	$MEETINGS/2026-01-06-acme.sync-conflict-20260106-101010-ABCDEF.md"
  run_job
  assert_equal "$status" 1
}

@test "five new meetings are listed three at a time, oldest first" {
  start_watching
  local day
  for day in 9 8 7 6 5; do
    meeting "2026-01-0$day-brave.md" "$day Jan 2026 at 10:00"
  done
  run_job
  assert_equal "$(printf '%s\n' "$output" | grep '^new' | cut -f3 | tr '\n' '|')" "5 Jan 2026 at 10:00|6 Jan 2026 at 10:00|7 Jan 2026 at 10:00|"
  assert_contains "$output" "later	2 more meetings left for the next run"
  run_job
  assert_equal "$(printf '%s\n' "$output" | cut -f3 | tr '\n' '|')" "8 Jan 2026 at 10:00|9 Jan 2026 at 10:00|"
}

@test "a meeting of a run that failed is listed again at the next run" {
  start_watching
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run precheck
  assert_equal "$status" 0
  run precheck
  assert_equal "$status" 0
  assert_contains "$output" "2026-01-06-brave.md"
}

@test "rename takes the date from the Date line and never overwrites" {
  meeting 2026-01-31-brave.md "6 Jan 2026 at 14:30"
  meeting 2026-01-07-other.md "6 Jan 2026 at 16:00"
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-31-brave.md" acme delivery-date --dry-run
  assert_equal "$output" "would rename 2026-01-31-brave.md -> 2026-01-06-acme-delivery-date.md"
  assert_exists "$MEETING_WATCH_DIR/2026-01-31-brave.md"
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-31-brave.md" acme delivery-date
  assert_equal "$status" 0
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-07-other.md" acme delivery-date
  assert_equal "$status" 2
  assert_contains "$output" "already exists"
  assert_equal "$(files)" "2026-01-06-acme-delivery-date.md 2026-01-07-other.md "
}

@test "rename refuses a name that is not ASCII kebab-case or a file outside the meetings" {
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-06-brave.md" acme "Date de livraison"
  assert_equal "$status" 2
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-06-brave.md" acme "réunion"
  assert_equal "$status" 2
  run "$REPO_ROOT/bin/meeting-watch" rename "$MEETING_WATCH_DIR/2026-01-06-brave.md" ../x subject
  assert_equal "$status" 2
  echo "**Date:** 6 Jan 2026 at 14:30" > "$BATS_TEST_TMPDIR/elsewhere.md"
  run "$REPO_ROOT/bin/meeting-watch" rename "$BATS_TEST_TMPDIR/elsewhere.md" acme subject
  assert_equal "$status" 2
  assert_equal "$(files)" "2026-01-06-brave.md "
  assert_exists "$BATS_TEST_TMPDIR/elsewhere.md"
}

@test "show prints the meeting without its inline images" {
  meeting 2026-01-06-brave.md "6 Jan 2026 at 14:30"
  run "$REPO_ROOT/bin/meeting-watch" show "$MEETING_WATCH_DIR/2026-01-06-brave.md"
  assert_equal "$status" 0
  assert_contains "$output" "You: on livre vendredi."
  assert_not_contains "$output" "base64"
}
