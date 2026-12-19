#!/usr/bin/env bats
#
# block-navette-info-handback.sh, the Stop hook, refuses once to hand
# back on a non-empty « Needs you » while the session's navette item
# is still info.
#

load helpers

setup() {
  setup_sandbox
  export PATH="$PATH:$(dirname "$(command -v jq)")"
  TRANSCRIPT="$BATS_TEST_TMPDIR/session.jsonl"
  : > "$TRANSCRIPT"
  item_status info
}

item_status() {
  stub navette "printf '[{\"key\":\"x\",\"status\":\"%s\"}]\\n' '$1'"
}

ran_bash() {
  jq -cn --arg command "$1" \
    '{type: "assistant", message: {content: [{type: "tool_use", name: "Bash", input: {command: $command}}]}}' >> "$TRANSCRIPT"
}

stop_with() {
  jq -cn --arg message "$1" --arg transcript "$TRANSCRIPT" --argjson active "${2:-false}" \
    '{hook_event_name: "Stop", stop_hook_active: $active, last_assistant_message: $message, transcript_path: $transcript}' \
    | "$REPO_ROOT/claude/hooks/block-navette-info-handback.sh"
}

@test "a grilling recap awaiting validation while the item is still info cannot end the turn" {
  ran_bash 'navette post --key "worktree:app:loop" --type feature --title "Boucle" --status info'
  run stop_with $'Récapitulatif du cadrage.\n\n**Goal** : boucle\n**Next** : implémenter\n**Needs you** : valider ce récapitulatif.'
  assert_equal "$status" 2
  assert_contains "$output" "worktree:app:loop"
  assert_contains "$output" "--template plan"
  assert_equal "$(stub_calls navette)" "items --json --key worktree:app:loop"
}

@test "nothing expected from the user lets the turn end without asking navette" {
  ran_bash 'navette post --key worktree:app:loop --status info'
  for message in '**Needs you** : rien' '**Needs you**: nothing.' '**Needs you :** rien.' \
    "**Needs you** : rien pour l'instant ; la CI tourne" '**Needs you:** none' 'Done, all pushed.'; do
    run stop_with "$message"
    assert_equal "$status" 0
  done
  assert_equal "$(stub_calls navette)" ""
}

@test "a « Needs you » whose value starts on the next line is read there" {
  ran_bash 'navette post --key worktree:app:loop --status info'
  run stop_with $'**Needs you** :\n\n- choisir une variante\n- valider la liste'
  assert_equal "$status" 2
}

@test "an item already waiting, blocked, unread or done lets the turn end" {
  ran_bash 'navette post --key worktree:app:loop --status waiting'
  for item in waiting blocked unread done; do
    item_status "$item"
    run stop_with '**Needs you** : cliquer sur merger dans l item'
    assert_equal "$status" 0
  done
}

@test "the turn after the reminder always ends" {
  ran_bash 'navette post --key worktree:app:loop --status info'
  run stop_with '**Needs you** : valider le cadrage' true
  assert_equal "$status" 0
  assert_equal "$(stub_calls navette)" ""
}

@test "the session's item is its last own post, never one made for another session" {
  ran_bash 'KEY="worktree:app:loop"; navette post --key "$KEY" --type feature --title "Boucle" --status info'
  ran_bash 'env -u CLAUDE_CODE_BRIDGE_SESSION_ID -u HERDR_PANE_ID navette post --key "worktree:dotfiles:other" --status info'
  run stop_with '**Needs you** : valider le cadrage'
  assert_equal "$status" 2
  assert_equal "$(stub_calls navette)" "items --json --key worktree:app:loop"
}

@test "a session without navette item, or with navette failing or missing, ends its turn" {
  run stop_with '**Needs you** : valider le cadrage'
  assert_equal "$status" 0
  ran_bash 'navette post --key worktree:app:loop --status info'
  stub navette 'echo "serveur navette indisponible" >&2; exit 1'
  run stop_with '**Needs you** : valider le cadrage'
  assert_equal "$status" 0
  rm "$STUB_DIR/navette"
  run stop_with '**Needs you** : valider le cadrage'
  assert_equal "$status" 0
}
