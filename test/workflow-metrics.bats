#!/usr/bin/env bats
#
# workflow-metrics corrections, the precheck of the correction-watch ags
# job, on hand-written transcripts: which messages count as corrections,
# how they are grouped, when the job runs, and that no message reaches
# its output. Then the two measures that once blamed pr-proof for a slower
# week: the step a Codex review counts for, and usage limit pauses.
#

bats_require_minimum_version 1.5.0

load helpers

setup() {
  setup_sandbox
  export WORKFLOW_METRICS_CLAUDE_DIR="$BATS_TEST_TMPDIR/projects"
  export WORKFLOW_METRICS_STATE_DIR="$BATS_TEST_TMPDIR/state"
  unset AGS_STAGED_STATE_DIR AGS_JOB_STATE_DIR
  mkdir -p "$WORKFLOW_METRICS_CLAUDE_DIR/-work-app" "$HOME/.claude/skills/pr-proof"
  NOW=$(date -u +%Y-%m-%dT%H:%M:%S)
  LINE=0
}

transcript() {
  TRANSCRIPT="$WORKFLOW_METRICS_CLAUDE_DIR/-work-app/$1.jsonl"
  : > "$TRANSCRIPT"
}

human() {
  LINE=$((LINE + 1))
  printf '{"type":"user","uuid":"u%s","timestamp":"%s.%03dZ","cwd":"/work/app","origin":{"kind":"human"},"message":{"role":"user","content":"%s"}}\n' \
    "$LINE" "$NOW" "$LINE" "$1" >> "$TRANSCRIPT"
}

interrupted() {
  LINE=$((LINE + 1))
  printf '{"type":"user","uuid":"u%s","timestamp":"%s.%03dZ","cwd":"/work/app","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}\n' \
    "$LINE" "$NOW" "$LINE" >> "$TRANSCRIPT"
}

tool() {
  LINE=$((LINE + 1))
  printf '{"type":"assistant","uuid":"a%s","timestamp":"%s.%03dZ","cwd":"/work/app","message":{"role":"assistant","content":[{"type":"tool_use","id":"t%s","name":"%s","input":%s}]}}\n' \
    "$LINE" "$NOW" "$LINE" "$LINE" "$1" "${2:-{\}}" >> "$TRANSCRIPT"
}

skill() {
  tool Skill "{\"skill\":\"$1\"}"
}

two_sessions_corrected_after_pr_proof() {
  transcript s1
  human "Prouve la PR"
  skill pr-proof
  human "non, refais la capture en 390 px"
  human "pourquoi tu as encore oublié le mobile"
  transcript s2
  human "Prouve la PR"
  skill pr-proof
  tool Bash '{"command":"screencast"}'
  interrupted
  human "la vidéo est trop rapide"
}

@test "corrections recurring after a skill are handed to the job, by key and count only" {
  two_sessions_corrected_after_pr_proof

  run "$REPO_ROOT/bin/workflow-metrics" corrections --new

  [ "$status" -eq 0 ]
  assert_contains "$output" "correction:skill:pr-proof"$'\t'"3 corrections dans 2 sessions"
  assert_contains "$output" "interruption 1"
  [[ "$output" != *"capture"* && "$output" != *"mobile"* && "$output" != *"vidéo"* ]]
}

@test "the messages of a key are readable locally" {
  two_sessions_corrected_after_pr_proof

  run "$REPO_ROOT/bin/workflow-metrics" corrections show correction:skill:pr-proof

  [ "$status" -eq 0 ]
  assert_contains "$output" "non, refais la capture en 390 px"
  assert_contains "$output" "la vidéo est trop rapide"
}

@test "the job does not run when no correction recurs" {
  transcript s1
  human "non, commence par le modèle"
  human "ok merci"

  run --separate-stderr "$REPO_ROOT/bin/workflow-metrics" corrections --new

  [ "$status" -eq 1 ]
  [ -z "$stderr" ]
  assert_equal "$output" "aucune correction récurrente nouvelle"
}

@test "first messages, navette actions and broadcasts are not corrections" {
  for session in s1 s2 s3; do
    transcript "$session"
    human "non, reprends le ticket depuis le début"
    human "[navette] Action demandée : refais la preuve"
    human "Arrête tout de suite toutes tes CI locales, la machine est saturée"
  done

  run "$REPO_ROOT/bin/workflow-metrics" corrections

  [ "$status" -eq 0 ]
  assert_contains "$output" "(0 candidats, 0 sessions)"
}

@test "a correction key turned down is no longer handed" {
  two_sessions_corrected_after_pr_proof
  "$REPO_ROOT/bin/workflow-metrics" reject correction:skill:pr-proof --reason "captures déjà corrigées"

  run "$REPO_ROOT/bin/workflow-metrics" corrections --new

  [ "$status" -eq 1 ]
}

@test "under ags, only the keys ags seen has not handed yet are listed" {
  two_sessions_corrected_after_pr_proof
  transcript s3
  human "Publie la page"
  skill upload-assets
  human "non, protège-la par mot de passe"
  human "pourquoi tu l'as mise en public"
  transcript s4
  human "Publie la page"
  skill upload-assets
  human "non, refais l'upload dans le bon dossier"
  stub ags 'grep -v "^correction:skill:pr-proof$" || true'
  export AGS_STAGED_STATE_DIR="$BATS_TEST_TMPDIR/staged"

  run "$REPO_ROOT/bin/workflow-metrics" corrections --new

  [ "$status" -eq 0 ]
  assert_contains "$output" "Groupes récurrents nouveaux :"$'\n'"correction:skill:upload-assets"$'\t'
  [[ "$(sed -n '2,3p' <<< "$output")" != *"pr-proof"* ]]
}

@test "a failing ags seen is an error, not a quiet skip" {
  two_sessions_corrected_after_pr_proof
  stub ags 'echo "state unreadable" >&2; exit 2'
  export AGS_STAGED_STATE_DIR="$BATS_TEST_TMPDIR/staged"

  run --separate-stderr "$REPO_ROOT/bin/workflow-metrics" corrections --new

  [ "$status" -ne 0 ]
  assert_contains "$stderr" "ags seen failed: state unreadable"
}

ci_run() {
  local file="$1" step="$2" commit="$3" state="$4" digest="$5" failed="$6"
  local failures=0
  [[ "$failed" == "[]" ]] || failures=1
  printf '{"name":"navette w %s","project":"navette","worktree":"w","step":"%s","commit":"%s",%s,"status":%s,"queued_at":%s,"started_at":%s,"ended_at":%s,"cpu_ms":3600000,"tests":10,"failures":%s,"failed_tests":%s,"failed_truncated":false,"tests_digest":"%s"}\n' \
    "$step" "$step" "$commit" "$state" "$failures" "$NOW_EPOCH" "$NOW_EPOCH" "$NOW_EPOCH" "$failures" "$failed" "$digest" \
    >> "$WORKFLOW_METRICS_CI_SLOT_DIR/$file"
}

@test "flaky lists a test that failed then passed on the same commit and clean worktree, across monthly files" {
  export WORKFLOW_METRICS_CI_SLOT_DIR="$BATS_TEST_TMPDIR/ci-slot"
  mkdir -p "$WORKFLOW_METRICS_CI_SLOT_DIR"
  NOW_EPOCH=$(date +%s)
  echo '{"name":"old","cwd":"/work/app","weight":1,"priority":"normal","queued_at":1,"started_at":1,"ended_at":1,"status":0}' \
    > "$WORKFLOW_METRICS_CI_SLOT_DIR/history.jsonl"
  ci_run history-2026-11.jsonl "End to end" c1 '"dirty":false' d1 '["Inbox shows the item"]'
  ci_run history-2026-12.jsonl "End to end" c1 '"dirty":false' d1 '[]'
  ci_run history-2026-12.jsonl "End to end" c2 '"dirty":true' d1 '["Login after a fix"]'
  ci_run history-2026-12.jsonl "End to end" c2 '"dirty":true' d1 '[]'
  ci_run history-2026-12.jsonl "End to end" c3 '"dirty":false' d1 '["Subset passes"]'
  ci_run history-2026-12.jsonl "End to end" c3 '"dirty":false' d2 '[]'
  ci_run history-2026-12.jsonl "Server tests" c4 '"dirty":true,"inputs_hash":"h1"' d3 '["Same inputs"]'
  ci_run history-2026-12.jsonl "Server tests" c4 '"dirty":true,"inputs_hash":"h1"' d3 '[]'

  run "$REPO_ROOT/bin/workflow-metrics" flaky --json
  [ "$status" -eq 0 ]
  tests="$(echo "$output" | ruby -rjson -e 'puts JSON.parse($stdin.read).flat_map { |p| p["tests"].map { |t| t["test"] } }.sort')"
  [ "$tests" = "$(printf 'Inbox shows the item\nSame inputs')" ]
  echo "$output" | ruby -rjson -e 'p = JSON.parse($stdin.read).first; exit(p["failed_only_by_flaky"] == 2 && p["core_hours_failed_only_by_flaky"] == 2.0 ? 0 : 1)'
}

worktree_session() {
  local worktree="$1" name="$2" folder
  folder="$WORKFLOW_METRICS_CLAUDE_DIR/$(tr -c '[:alnum:]\n' '-' <<< "$worktree")"
  mkdir -p "$folder"
  TRANSCRIPT="$folder/$name.jsonl"
  : > "$TRANSCRIPT"
  human "Fais le sujet"
  tool Bash '{"command":"git push"}'
  sed -i.bak "s#\"cwd\":\"/work/app\"#\"cwd\":\"$worktree\"#" "$TRANSCRIPT"
  rm "$TRANSCRIPT.bak"
}

frozen() {
  jq -cS 'del(.snapshot_at)' "$WORKFLOW_METRICS_STATE_DIR/topics.jsonl"
}

@test "snapshot freezes the same measures whether it reads one topic or all of them" {
  transcript launcher
  tool Bash '{"command":"dclaude --brief-file /tmp/b worktrees/topic"}'
  worktree_session /work/app/worktrees/topic s1
  worktree_session /work/app/worktrees/topic-suite s2
  worktree_session /work/app/worktrees/unrelated s3

  run -0 "$REPO_ROOT/bin/workflow-metrics" snapshot /work/app/worktrees/topic
  local from_all
  from_all="$(frozen)"
  [ -f "$WORKFLOW_METRICS_STATE_DIR/rates.json" ]
  rm -r "$WORKFLOW_METRICS_STATE_DIR/topics.jsonl" "$WORKFLOW_METRICS_STATE_DIR/cache"

  run -0 "$REPO_ROOT/bin/workflow-metrics" snapshot /work/app/worktrees/topic
  assert_equal "$(frozen)" "$from_all"
  assert_equal "$(jq -r .name <<< "$from_all")" topic
  assert_equal "$(find "$WORKFLOW_METRICS_STATE_DIR/cache/claude" -type f | wc -l | tr -d ' ')" 3
}

at() {
  printf '2026-12-23T%s.000Z' "$1"
}

topic_transcript() {
  mkdir -p "$WORKFLOW_METRICS_CLAUDE_DIR/-work-app-worktrees-topic"
  TRANSCRIPT="$WORKFLOW_METRICS_CLAUDE_DIR/-work-app-worktrees-topic/s1.jsonl"
  topic_line "$(at 10:00:00)" '"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"Go"}'
}

topic_line() {
  printf '{"timestamp":"%s","cwd":"/work/app/worktrees/topic",%s}\n' "$1" "$2" >> "$TRANSCRIPT"
}

topic_tool() {
  topic_line "$(at "$1")" "\"type\":\"assistant\",\"message\":{\"id\":\"$2\",\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"$3\",\"name\":\"$4\",\"input\":$5}]}"
}

topic_result() {
  topic_line "$(at "$1")" "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"$2\",\"content\":\"ok\"}]}"
}

both_skills_in_one_message() {
  topic_tool 10:01:00 m1 t1 Skill '{"skill":"codex-review"}'
  topic_tool 10:01:00 m1 t2 Skill '{"skill":"pr-proof"}'
  topic_result 10:01:00 t1
  topic_result 10:01:00 t2
}

codex_run_then_publish() {
  topic_tool 10:02:00 m2 t3 Bash '{"command":"~/.claude/skills/codex-review/scripts/codex-review.sh prompt.md"}'
  topic_result 10:12:00 t3
  topic_tool 10:13:00 m3 t4 Bash '{"command":"~/.claude/skills/codex-review/scripts/agentic-review publish"}'
  topic_result 10:14:00 t4
}

hand_over() {
  topic_tool "$1" m9 t9 Bash '{"command":"navette post --key k --status waiting --link https://github.com/a/b/pull/1"}'
  topic_result "$1" t9
}

step_seconds() {
  "$REPO_ROOT/bin/workflow-metrics" show topic --json | jq -r --arg step "$1" --arg field "$2" '.steps[$step][$field] // 0 | round'
}

@test "the Codex review counts for codex-review when both skills load in one message, and pr-proof starts once it is published" {
  topic_transcript
  both_skills_in_one_message
  codex_run_then_publish
  hand_over 10:20:00
  [ "$(step_seconds codex-review wall)" -eq 780 ]
  [ "$(step_seconds codex-review codex)" -eq 600 ]
  [ "$(step_seconds pr-proof wall)" -eq 360 ]
}

@test "the wait between the usage limit and its reset is a limit pause, not model time" {
  topic_transcript
  topic_line "$(at 10:05:00)" '"type":"assistant","error":"rate_limit","message":{"id":"m1","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You'"'"'ve hit your 5-hour limit · resets 11am"}]}'
  topic_line "$(at 10:05:00)" '"type":"system","subtype":"informational","content":"Usage limit reached · set to continue automatically at 11am"'
  topic_line "$(at 11:05:00)" '"type":"system","subtype":"informational","content":"Usage limit reset · Continuing automatically"'
  hand_over 11:06:00
  [ "$(step_seconds implementation limit)" -eq 3600 ]
  [ "$(step_seconds implementation model)" -eq 360 ]
  run "$REPO_ROOT/bin/workflow-metrics" show topic
  [[ "$output" == *"active 6m"* ]]
}
