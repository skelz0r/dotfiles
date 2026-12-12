#!/usr/bin/env bats
#
# workflow-metrics corrections, the precheck of the correction-watch ags
# job, on hand-written transcripts: which messages count as corrections,
# how they are grouped, when the job runs, and that no message reaches
# its output.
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
