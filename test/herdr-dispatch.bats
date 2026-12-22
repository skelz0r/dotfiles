#!/usr/bin/env bats
#
# herdr-dispatch against fake-herdr (faithful to herdr 0.9.3), never the
# real herdr: a /clear sent to a real -main destroys its context. HOME is
# sandboxed too, so a real herdr would not even find its socket.
#

load helpers

FIXTURES="$REPO_ROOT/test/fixtures/herdr-dispatch"

setup() {
  setup_sandbox
  export FAKE_HERDR_WORLD="$BATS_TEST_TMPDIR/world"
  export HERDR_DISPATCH_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export HERDR_DISPATCH_SETTLE_SECONDS=0.2
  mkdir -p "$FAKE_HERDR_WORLD/agents" "$BATS_TEST_TMPDIR/bin"
  cp "$FIXTURES/fake-herdr" "$STUB_DIR/herdr"
  chmod +x "$STUB_DIR/herdr"
  cp "$FIXTURES/fake-claude" "$STUB_DIR/claude"
  chmod +x "$STUB_DIR/claude"
  ln -s "$REPO_ROOT/bin/herdr-dispatch" "$BATS_TEST_TMPDIR/bin/herdr-dispatch"
  ln -s "$REPO_ROOT/bin/dclaude" "$BATS_TEST_TMPDIR/bin/dclaude"
  DISPATCH="$BATS_TEST_TMPDIR/bin/herdr-dispatch"
}

teardown() {
  pkill -f "$BATS_TEST_TMPDIR/" 2> /dev/null || true
}

add_workspace() {
  mkdir -p "$FAKE_HERDR_WORLD/workspaces"
  printf '%s\t%s\t%s' "$2" "$3" "${4:-}" > "$FAKE_HERDR_WORLD/workspaces/$1"
}

add_agent() {
  mkdir -p "$FAKE_HERDR_WORLD/agents/$1"
  echo "$2" > "$FAKE_HERDR_WORLD/agents/$1/workspace_id"
  echo "$3" > "$FAKE_HERDR_WORLD/agents/$1/status"
  echo "session-of-$1" > "$FAKE_HERDR_WORLD/agents/$1/session"
}

set_status() {
  echo "$2" > "$FAKE_HERDR_WORLD/agents/$1/status"
}

prompts_of() {
  cat "$FAKE_HERDR_WORLD/agents/$1/prompts" 2> /dev/null || true
}

starts() {
  awk -F '|' '{ print $1 " " $4 }' "$FAKE_HERDR_WORLD/launches" 2> /dev/null || true
}

accounts() {
  awk -F '|' -v home="$HOME" '{ sub("^" home "/", "~/", $2); print $1 " " ($2 == "" ? "global" : $2) }' "$FAKE_HERDR_WORLD/launches" 2> /dev/null || true
}

enqueue_main() {
  printf '%s' "$3" | "$DISPATCH" enqueue --workspace "$1" --label "$2" > /dev/null
}

enqueue_pane() {
  local context=()
  [[ "$3" == "clear" ]] || context=(--keep-context)
  printf '%s' "$4" | "$DISPATCH" enqueue --workspace "$1" --pane "$2" ${context[@]+"${context[@]}"} > /dev/null
}

dispatch_status() {
  "$DISPATCH" status
}

job_states() {
  dispatch_status | cut -f4 | tr '\n' ' '
}

stored_states() {
  cat "$HERDR_DISPATCH_STATE_DIR"/jobs/*/state
}

wait_until() {
  local deadline=$((SECONDS + $1))
  shift
  while [[ $SECONDS -lt $deadline ]]; do
    eval "$*" && return 0
    sleep 0.3
  done
  echo "timed out waiting for: $*"
  return 1
}

@test "a send to a busy agent waits until it is idle again" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "My request"
  sleep 3
  assert_equal "$(prompts_of home-main)" ""
  assert_equal "$(job_states)" "queued "
  set_status home-main idle
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|My request"
}

@test "a send to a blocked agent waits until it is done" {
  add_agent acme_app-main w2 blocked
  enqueue_main w2 'acme_app' "Fix the bug"
  sleep 3
  assert_equal "$(prompts_of acme_app-main)" ""
  set_status acme_app-main "done"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of acme_app-main)" "done|/clear
done|Fix the bug"
}

@test "two sends to a busy agent go out in order, each after a /clear" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "First"
  sleep 1.1
  enqueue_main w1 '~' "Second"
  sleep 2
  assert_equal "$(job_states)" "queued queued "
  set_status home-main idle
  wait_until 25 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|First
idle|/clear
idle|Second"
}

@test "a missing -main is created in the first tab of the workspace, in the cwd of its first pane" {
  enqueue_main w1 '~' "Cold request"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(cat "$FAKE_HERDR_WORLD/splits")" "pane split w1:p1 --direction down --cwd /work/project --no-focus"
  assert_equal "$(starts)" "w1:p2 --dangerously-skip-permissions --remote-control home—main"
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Cold request"
}

@test "an agent with the same name in another workspace is never targeted" {
  add_agent home-main w9 idle
  enqueue_main w1 '~' "Wrong target"
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_equal "$(prompts_of home-main)" ""
  assert_equal "$(dispatch_status | cut -f2-5)" "w1	home-main	failed	agent home-main belongs to workspace w9"
}

@test "a renamed workspace keeps its -main, with or without a label given" {
  add_agent herdr-ios-companion-main wH working
  add_agent wH:pG wH idle
  add_workspace wH 6 '📯 Heraldr'
  enqueue_main wH '📯 Heraldr' "With the label"
  printf 'Label read from herdr' | "$DISPATCH" enqueue --workspace wH > /dev/null
  sleep 2
  set_status herdr-ios-companion-main idle
  wait_until 25 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of herdr-ios-companion-main | grep -c '^idle|/clear$')" "2"
  assert_equal "$(starts)" ""
  assert_equal "$(prompts_of wH:pG)" ""
}

@test "a -main renamed while a send waits for it is never duplicated" {
  add_agent herdr-ios-companion-main wH working
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/locks/herdr-ios-companion-main"
  echo $$ > "$HERDR_DISPATCH_STATE_DIR/locks/herdr-ios-companion-main/pid"
  enqueue_main wH '📯 Heraldr' "Before the rename"
  sleep 1
  mv "$FAKE_HERDR_WORLD/agents/herdr-ios-companion-main" "$FAKE_HERDR_WORLD/agents/heraldr-main"
  rm -rf "$HERDR_DISPATCH_STATE_DIR/locks/herdr-ios-companion-main"
  "$DISPATCH" run herdr-ios-companion-main
  assert_equal "$(job_states)|$(starts)|$(prompts_of heraldr-main)" "failed ||"
  assert_equal "$(dispatch_status | cut -f5)" "herdr-ios-companion-main is gone, the -main of wH is now heraldr-main: resend the request"
}

@test "the -main of another workspace is never targeted" {
  add_agent apistration-main w9 idle
  enqueue_main wH '📯 Heraldr' "For Heraldr"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(starts | cut -d' ' -f1)|$(prompts_of heraldr-main)" "wH:p2|idle|/clear
idle|For Heraldr"
  assert_equal "$(prompts_of apistration-main)" ""
}

@test "with several -main in a workspace, only the one named after the label is targeted" {
  add_agent local_events-main w8 idle
  add_agent morris-main w8 idle
  enqueue_main w8 '🟡 Morris' "For Morris"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of morris-main)|$(prompts_of local_events-main)" "idle|/clear
idle|For Morris|"
  run bash -c "echo x | '$DISPATCH' enqueue --workspace w8 --label Archives"
  assert_equal "$status" 2
  assert_equal "$output" "several -main agents in w8: local_events-main morris-main"
  assert_equal "$(job_states)|$(starts)" "sent |"
}

@test "a send to the Claude of a pane goes out as is, without /clear" {
  add_agent wB:pG wB idle
  enqueue_pane wB wB:pG keep "The button is too small"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of wB:pG)" "idle|The button is too small"
  assert_equal "$(dispatch_status | cut -f2-4)" "wB	wB:pG	sent"
  assert_equal "$(starts)" ""
}

@test "a send to a pane clears the context unless asked to keep it" {
  add_agent wB:pG wB "done"
  enqueue_pane wB wB:pG clear "Start over"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of wB:pG)" "done|/clear
done|Start over"
}

@test "sends to a busy or blocked pane wait, in order" {
  add_agent wB:pG wB blocked
  enqueue_pane wB wB:pG keep "First feedback"
  sleep 1.1
  enqueue_pane wB wB:pG keep "Second feedback"
  sleep 2
  assert_equal "$(prompts_of wB:pG)|$(job_states)" "|queued queued "
  set_status wB:pG working
  sleep 2
  assert_equal "$(prompts_of wB:pG)" ""
  set_status wB:pG idle
  wait_until 15 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of wB:pG)" "idle|First feedback
idle|Second feedback"
}

@test "a pane of another workspace or without Claude is never targeted" {
  add_agent w9:p3 w9 idle
  add_agent wB:p7 wB idle
  echo codex > "$FAKE_HERDR_WORLD/agents/wB:p7/kind"
  enqueue_pane wB w9:p3 keep "Wrong workspace"
  enqueue_pane wB wB:pZ keep "Closed pane"
  enqueue_pane wB wB:p7 keep "Not a Claude"
  wait_until 10 '[[ "$(job_states)" == "failed failed failed " ]]'
  assert_equal "$(prompts_of w9:p3)$(prompts_of wB:p7)$(starts)" ""
  assert_equal "$(dispatch_status | cut -f3,5 | sort)" "w9:p3	pane w9:p3 belongs to workspace w9
wB:p7	no Claude left in pane wB:p7
wB:pZ	no Claude left in pane wB:pZ"
}

@test "a malformed pane or an unknown option are refused without a job" {
  run bash -c "echo x | '$DISPATCH' enqueue --workspace wB --pane 'wB:p1;rm'"
  assert_equal "$status|$output" "2|invalid pane: wB:p1;rm"
  run bash -c "echo x | '$DISPATCH' enqueue --workspace wB --pane wB:p1 --maybe"
  assert_equal "$status" 2
  run bash -c "echo x | '$DISPATCH' enqueue --pane wB:p1"
  assert_equal "$status" 2
  run bash -c "echo x | '$DISPATCH' enqueue --workspace wB --cwd /tmp"
  assert_equal "$status" 2
  assert_equal "$(job_states)" ""
}

@test "a pane whose Claude is replaced while waiting receives nothing" {
  add_agent wB:pG wB working
  enqueue_pane wB wB:pG keep "For the old Claude"
  sleep 2
  echo codex > "$FAKE_HERDR_WORLD/agents/wB:pG/kind"
  set_status wB:pG idle
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_equal "$(prompts_of wB:pG)" ""
}

@test "the pane of a named agent is never targeted as a pane" {
  add_agent wB:pG wB idle
  echo acme-main > "$FAKE_HERDR_WORLD/agents/wB:pG/name"
  enqueue_pane wB wB:pG keep "Bypass the main queue"
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_equal "$(prompts_of wB:pG)" ""
  assert_equal "$(dispatch_status | cut -f5)" "pane wB:pG is agent acme-main: target it by name"
}

@test "a send goes out only once Claude has started the previous one, never during its startup" {
  add_agent home-main w1 idle
  echo 3 > "$FAKE_HERDR_WORLD/agents/home-main/turn_seconds"
  enqueue_main w1 '~' "First"
  enqueue_main w1 '~' "Second"
  wait_until 40 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|First
idle|/clear
idle|Second"
}

@test "a Claude that herdr takes more than 5 s to see working does not get the next /clear during its startup" {
  export FAKE_HERDR_DETECTION_DELAY=7
  add_agent home-main w1 idle
  echo 2 > "$FAKE_HERDR_WORLD/agents/home-main/turn_seconds"
  enqueue_main w1 '~' "Slow"
  enqueue_main w1 '~' "Next"
  wait_until 60 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Slow
idle|/clear
idle|Next"
}

@test "six sends in the same second go out in arrival order" {
  add_agent wB:pG wB working
  echo 0.3 > "$FAKE_HERDR_WORLD/agents/wB:pG/turn_seconds"
  for request in one two three four five six; do
    enqueue_pane wB wB:pG keep "$request"
  done
  set_status wB:pG idle
  wait_until 40 '[[ "$(job_states)" == "sent sent sent sent sent sent " ]]'
  assert_equal "$(prompts_of wB:pG | cut -d '|' -f2 | tr '\n' ' ')" "one two three four five six "
}

@test "a send waits for the counter held by another send, even before that one wrote its pid" {
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/locks/sequence"
  printf 'x' | "$DISPATCH" enqueue --workspace wB --pane wB:pG --keep-context > /dev/null 2>&1 &
  sleep 1
  assert_equal "$(job_states)" ""
  rmdir "$HERDR_DISPATCH_STATE_DIR/locks/sequence"
  wait_until 10 '[[ -n "$(job_states)" ]]'
  assert_equal "$(job_states | wc -w | tr -d ' ')" "1"
}

@test "an empty label or an empty prompt create no send" {
  run bash -c "echo x | '$DISPATCH' enqueue --workspace w1 --label ''"
  assert_equal "$status|$output" "2|invalid label"
  run bash -c "printf '' | '$DISPATCH' enqueue --workspace w1 --label '~'"
  assert_equal "$status|$output" "2|empty prompt"
  assert_equal "$(job_states)" ""
}

@test "the job id goes alone to stdout and replaces {{job_id}} in the prompt" {
  add_agent wB:pG wB working
  job_id="$(printf 'answer with {{job_id}}, again {{job_id}}' | "$DISPATCH" enqueue --workspace wB --pane wB:pG --keep-context 2> /dev/null)"
  [[ "$job_id" =~ ^[0-9]{14}-[0-9]{12}-[0-9a-f]{8}$ ]]
  assert_equal "$(cat "$HERDR_DISPATCH_STATE_DIR/jobs/$job_id/prompt")" "answer with $job_id, again $job_id"
}

@test "a prompt cut before the size its sender announced is refused, nothing is sent" {
  add_agent wB:pG wB idle
  for request in 'Delete the old exports but' ''; do
    run bash -c "printf '%s' '$request' | '$DISPATCH' enqueue --workspace wB --pane wB:pG --bytes 60"
    assert_equal "$status|$output" "2|incomplete prompt: ${#request} bytes received, 60 expected"
  done
  assert_equal "$(job_states)|$(ls "$HERDR_DISPATCH_STATE_DIR/jobs")|$(prompts_of wB:pG)" "||"
}

@test "a prompt cut in the middle of a character, without announced size, is refused and leaves nothing behind" {
  run bash -c "printf 'caf\\303' | LC_ALL=en_US.UTF-8 '$DISPATCH' enqueue --workspace w1 --label '~'"
  assert_equal "$status|$output" "2|unreadable prompt: invalid text"
  assert_equal "$(ls "$HERDR_DISPATCH_STATE_DIR/jobs")" ""
}

@test "a prompt of the announced size, counted in bytes before {{job_id}} is replaced, goes out whole" {
  add_agent wB:pG wB idle
  prompt='Décale le café — réponds avec {{job_id}}'
  size="$(printf '%s' "$prompt" | wc -c | tr -d ' ')"
  job_id="$(printf '%s' "$prompt" | "$DISPATCH" enqueue --workspace wB --pane wB:pG --keep-context --bytes "$size")"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of wB:pG)" "idle|Décale le café — réponds avec $job_id"
}

@test "an announced size that is not a number, or given with a start, is refused without a job" {
  for arguments in '--bytes' '--bytes -1' '--bytes 12k'; do
    run bash -c "printf 'abc' | '$DISPATCH' enqueue --workspace w1 --label '~' $arguments"
    assert_equal "$status" "2"
    assert_contains "$output" "--bytes needs the size of the prompt in bytes"
  done
  run bash -c "printf 'abc' | '$DISPATCH' enqueue --workspace w1 --label '~' --bytes 3 --start"
  assert_equal "$status" "2"
  assert_contains "$output" "--start reads no prompt: no --bytes"
  assert_equal "$(job_states)" ""
}

@test "a Claude that does not start fails the send with the herdr reason" {
  echo pane_not_ready > "$FAKE_HERDR_WORLD/start_error"
  enqueue_main w1 '~' "Cold request"
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_contains "$(dispatch_status | cut -f5)" 'pane run: {"error":{"code":"pane_not_ready"'
}

@test "a Claude stuck on a question at startup still gets the send once idle" {
  export HERDR_DISPATCH_START_TIMEOUT_MS=5000
  echo agent_not_ready > "$FAKE_HERDR_WORLD/start_error"
  enqueue_main w1 '~' "After the trust question"
  wait_until 10 '[[ -f "$FAKE_HERDR_WORLD/launches" ]]'
  sleep 2
  assert_equal "$(job_states)|$(prompts_of home-main)" "queued |"
  set_status home-main idle
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|After the trust question"
}

@test "a -main started in the home directory gets its trust question answered, then its sends in order" {
  add_workspace w1 1 '~' "$HOME"
  touch "$FAKE_HERDR_WORLD/asks_for_trust"
  enqueue_main w1 '~' "First"
  enqueue_main w1 '~' "Second"
  wait_until 30 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(starts | wc -l | tr -d ' ')" "1"
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|First
idle|/clear
idle|Second"
}

@test "a -main asking to trust another folder fails its send and the next one, until someone answers in its pane" {
  export HERDR_DISPATCH_START_TIMEOUT_MS=3000
  mkdir -p "$HOME/work/acme"
  add_workspace w2 2 acme "$HOME/work/acme"
  touch "$FAKE_HERDR_WORLD/asks_for_trust"
  enqueue_main w2 acme "First"
  enqueue_main w2 acme "Second"
  wait_until 20 '[[ "$(job_states)" == "failed failed " ]]'
  assert_equal "$(dispatch_status | cut -f5 | grep -c "asks whether to trust .*/work/acme: answer in pane w2:p2, then send again")" "2"
  assert_equal "$(prompts_of acme-main)$(cat "$FAKE_HERDR_WORLD/agents/acme-main/keys" 2> /dev/null)" ""
  "$STUB_DIR/herdr" pane send-keys w2:p2 down enter > /dev/null
  enqueue_main w2 acme "Third"
  wait_until 15 '[[ "$(job_states)" == "failed failed sent " ]]'
  assert_equal "$(prompts_of acme-main)" "idle|/clear
idle|Third"
}

@test "a send to a -main already stuck on the trust question of the home directory goes out" {
  add_agent home-main w1 blocked
  rm "$FAKE_HERDR_WORLD/agents/home-main/session"
  echo "$HOME" > "$FAKE_HERDR_WORLD/agents/home-main/cwd"
  echo no > "$FAKE_HERDR_WORLD/agents/home-main/trust_cursor"
  enqueue_main w1 '~' "Stuck behind"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)|$(starts)" "idle|/clear
idle|Stuck behind|"
}

@test "start-main announces a -main stuck on a trust question instead of started" {
  export HERDR_DISPATCH_START_TIMEOUT_MS=3000
  mkdir -p "$HOME/work/acme"
  add_workspace w2 2 acme "$HOME/work/acme"
  touch "$FAKE_HERDR_WORLD/asks_for_trust"
  run "$DISPATCH" start-main --workspace w2
  assert_equal "$status" 1
  assert_contains "$output" "asks whether to trust $HOME/work/acme"
}

@test "a /clear without effect fails the send, without sending the prompt in the old context" {
  export HERDR_DISPATCH_CLEAR_TIMEOUT_SECONDS=2
  add_agent home-main w1 idle
  touch "$FAKE_HERDR_WORLD/agents/home-main/ignores_clear"
  enqueue_main w1 '~' "Clean context required"
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear"
  assert_equal "$(dispatch_status | cut -f5)" "/clear without a new session after 2s"
}

@test "a draft left in the input of the Claude is wiped instead of being sent with the /clear" {
  add_agent home-main w1 idle
  printf 'Ne pas me supprimer.' > "$FAKE_HERDR_WORLD/agents/home-main/draft"
  enqueue_main w1 '~' "Bump the dependencies"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Bump the dependencies"
}

@test "a draft left in the input of a pane is wiped even when the context is kept" {
  add_agent wB:pG wB idle
  printf 'half typed' > "$FAKE_HERDR_WORLD/agents/wB:pG/draft"
  enqueue_pane wB wB:pG keep "Go on"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of wB:pG)" "idle|Go on"
}

@test "the queue of an agent resumes after a dead runner that held its lock" {
  add_agent home-main w1 idle
  dead_pid="$(sh -c 'echo $$')"
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/locks/home-main"
  echo "$dead_pid" > "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid"
  enqueue_main w1 '~' "After the crash"
  wait_until 15 '[[ "$(stored_states)" == "sent" ]]'
  assert_equal "$(prompts_of home-main | tail -n 1)" "idle|After the crash"
}

@test "a queue lock without pid is never stolen while fresh, and recovered once abandoned" {
  add_agent home-main w1 idle
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/locks/home-main"
  enqueue_main w1 '~' "Behind a starting runner"
  sleep 2
  assert_equal "$(stored_states)|$(prompts_of home-main)" "queued|"
  touch -t "$(date -v-2M +%Y%m%d%H%M)" "$HERDR_DISPATCH_STATE_DIR/locks/home-main"
  wait_until 15 '[[ "$(stored_states)" == "sent" ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Behind a starting runner"
}

kill_runner_of() {
  kill -9 "$(cat "$HERDR_DISPATCH_STATE_DIR/locks/$1/pid")"
}

age_lock_of() {
  touch -t "$(date -v-2H +%Y%m%d%H%M)" "$HERDR_DISPATCH_STATE_DIR/locks/$1/pid"
}

@test "a queued send whose runner died goes out once the status is read, without another send" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "Before the reboot"
  wait_until 10 '[[ -f "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid" ]]'
  kill_runner_of home-main
  set_status home-main idle
  sleep 1
  assert_equal "$(prompts_of home-main)" ""
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Before the reboot"
}

@test "a queued send goes out after a reboot that gave the pid of its runner to another process" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "Before the reboot"
  wait_until 10 '[[ -f "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid" ]]'
  kill_runner_of home-main
  echo "$$" > "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid"
  age_lock_of home-main
  set_status home-main idle
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main | tail -n 1)" "idle|Before the reboot"
}

@test "a send whose runner died while sending is announced failed, never sent again, and frees the queue" {
  add_agent home-main w1 idle
  touch "$FAKE_HERDR_WORLD/agents/home-main/ignores_clear"
  enqueue_main w1 '~' "Maybe received"
  wait_until 10 '[[ "$(job_states)" == "sending " && -n "$(prompts_of home-main)" ]]'
  kill_runner_of home-main
  rm "$FAKE_HERDR_WORLD/agents/home-main/ignores_clear"
  wait_until 10 '[[ "$(job_states)" == "failed " ]]'
  assert_equal "$(dispatch_status | cut -f5)" "interrupted while sending: Claude may already have received this request, check before sending it again"
  enqueue_main w1 '~' "Next"
  wait_until 30 '[[ "$(job_states)" == "failed sent " ]]'
  assert_equal "$(prompts_of home-main | grep -v /clear)" "idle|Next"
}

@test "an interrupted send that Claude answered did arrive: it counts as sent and keeps its answer" {
  export FAKE_HERDR_DETECTION_DELAY=6
  add_agent home-main w1 idle
  job_id="$(printf 'Question' | "$DISPATCH" enqueue --workspace w1 --label '~')"
  wait_until 15 '[[ "$(prompts_of home-main | tail -n 1)" == "idle|Question" ]]'
  kill_runner_of home-main
  printf 'Yes.\n' | "$DISPATCH" answer "$job_id"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f5,6)|$("$DISPATCH" read-answer "$job_id")" "	answered|Yes."
}

@test "the send after an interrupted one leaves Claude the time to start on it" {
  export FAKE_HERDR_DETECTION_DELAY=6
  add_agent home-main w1 idle
  enqueue_main w1 '~' "Interrupted"
  wait_until 15 '[[ "$(prompts_of home-main | tail -n 1)" == "idle|Interrupted" ]]'
  kill_runner_of home-main
  enqueue_main w1 '~' "Next"
  wait_until 40 '[[ "$(job_states)" == "failed sent " ]]'
  assert_equal "$(prompts_of home-main | grep -c '^busy' || true)" "0"
}

@test "a queued send waits for herdr after a reboot instead of failing without it" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "Before the reboot"
  wait_until 10 '[[ -f "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid" ]]'
  kill_runner_of home-main
  mv "$STUB_DIR/herdr" "$STUB_DIR/herdr-ready"
  printf '#!/bin/sh\nexit 1\n' > "$STUB_DIR/herdr"
  chmod +x "$STUB_DIR/herdr"
  dispatch_status > /dev/null
  sleep 2
  assert_equal "$(job_states)" "queued "
  mv "$STUB_DIR/herdr-ready" "$STUB_DIR/herdr"
  set_status home-main idle
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main | tail -n 1)" "idle|Before the reboot"
}

@test "reading the status during a send leaves it to its runner" {
  export HERDR_DISPATCH_SETTLE_SECONDS=1
  add_agent home-main w1 idle
  enqueue_main w1 '~' "Only once"
  wait_until 10 '[[ "$(job_states)" == "sending " ]]'
  for _ in $(seq 5); do dispatch_status >> "$BATS_TEST_TMPDIR/seen" & polls+=($!); done
  for poll in "${polls[@]}"; do wait "$poll"; done
  assert_equal "$(cut -f4,5 "$BATS_TEST_TMPDIR/seen" | sort | uniq -c | tr -s ' ')" " 5 sending	"
  wait_until 20 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f5)|$(prompts_of home-main)" "|idle|/clear
idle|Only once"
}

@test "many statuses read at once after a crash restart a single runner" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "Only once"
  wait_until 10 '[[ -f "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid" ]]'
  kill_runner_of home-main
  set_status home-main idle
  for _ in $(seq 20); do dispatch_status > /dev/null & polls+=($!); done
  for poll in "${polls[@]}"; do wait "$poll"; done
  wait_until 20 '[[ "$(job_states)" == "sent " ]]'
  sleep 1
  assert_equal "$(dispatch_status | cut -f5)|$(prompts_of home-main)" "|idle|/clear
idle|Only once"
}

@test "a send made while start-main starts the -main goes out once it runs" {
  add_workspace wH 6 'Acme'
  echo agent_not_ready > "$FAKE_HERDR_WORLD/start_error"
  "$DISPATCH" start-main --workspace wH > "$BATS_TEST_TMPDIR/started" &
  wait_until 10 '[[ -f "$FAKE_HERDR_WORLD/launches" ]]'
  enqueue_main wH Acme "During the start"
  sleep 1
  wait_until 10 '! pgrep -f "$BATS_TEST_TMPDIR/bin/herdr-dispatch run acme-main" > /dev/null'
  set_status acme-main idle
  wait $!
  assert_equal "$(cat "$BATS_TEST_TMPDIR/started")" "started acme-main"
  wait_until 15 '[[ "$(prompts_of acme-main | tail -n 1)" == "idle|During the start" ]]'
}

@test "sent jobs are forgotten after an hour, failures after a day" {
  add_agent wB:pG wB idle
  for request in recent old; do enqueue_pane wB wB:pG keep "$request"; done
  for request in recent old; do enqueue_pane wB wB:pZ keep "$request"; done
  wait_until 20 '[[ "$(dispatch_status | cut -f4 | sort | paste -sd " " -)" == "failed failed sent sent" ]]'
  age_job() {
    local job
    for job in "$HERDR_DISPATCH_STATE_DIR"/jobs/*; do
      if [[ "$(cat "$job/agent")" == "$1" ]] && grep -qx "$2" "$job/prompt"; then
        touch -t "$(date -v-"$3" +%Y%m%d%H%M)" "$job/state"
      fi
    done
  }
  age_job wB:pG recent 59M
  age_job wB:pG old 61M
  age_job wB:pZ recent 23H
  age_job wB:pZ old 25H
  assert_equal "$(dispatch_status | cut -f3,4 | sort | tr '\t\n' ' |')" "wB:pG sent|wB:pZ failed|"
}

@test "the -main is named after the workspace label read from herdr" {
  local number=2 label agent failures=""
  while IFS=$'\t' read -r label agent; do
    add_workspace "w$number" "$number" "$label"
    printf 'Request' | "$DISPATCH" enqueue --workspace "w$number" > /dev/null
    actual="$(dispatch_status | awk -F '\t' -v w="w$number" '$2 == w { print $3 }')"
    [[ "$actual" == "$agent" ]] || failures+="$label → $actual (expected $agent)"$'\n'
    number=$((number + 1))
  done < "$FIXTURES/agent-names.tsv"
  assert_equal "$failures" ""
}

@test "an unknown workspace is refused without a job" {
  run bash -c "echo x | '$DISPATCH' enqueue --workspace w404"
  assert_equal "$status|$output" "2|workspace not found: w404"
  assert_equal "$(job_states)" ""
}

@test "--cwd on the path of a workspace's first tab targets its -main" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme" "$BATS_TEST_TMPDIR/projects/other"
  add_workspace w1 1 '🏠 Home' "$HOME"
  add_workspace wA 2 'Acme' "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace wO 3 'Other' "$BATS_TEST_TMPDIR/projects/other"
  add_agent acme-main wA idle
  assert_equal "$("$DISPATCH" workspace-for "$BATS_TEST_TMPDIR/projects/other/../acme")" "wA"
  printf 'From ags' | "$DISPATCH" enqueue --cwd "$BATS_TEST_TMPDIR/projects/acme" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f2,3)" "wA	acme-main"
  assert_equal "$(prompts_of acme-main)" "idle|/clear
idle|From ags"
}

@test "--cwd ~ targets Home, workspace number 1" {
  add_workspace w7 7 'Elsewhere' "$HOME"
  add_workspace wA 1 '🏠 Home' "/somewhere"
  add_agent home-main wA idle
  assert_equal "$("$DISPATCH" workspace-for '~')" "wA"
  assert_equal "$("$DISPATCH" workspace-for "$HOME")" "wA"
  printf 'For Home' | "$DISPATCH" enqueue --cwd '~' > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|For Home"
}

@test "--cwd on a path without workspace exits 2 without creating a job or a workspace" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/orphan"
  add_workspace w1 1 '🏠 Home' "$HOME"
  add_workspace w2 2 'Acme' "/elsewhere"
  run bash -c "echo x | '$DISPATCH' enqueue --cwd '$BATS_TEST_TMPDIR/projects/orphan'"
  assert_equal "$status" 2
  assert_contains "$output" "no herdr workspace has its first tab in"
  run bash -c "echo x | '$DISPATCH' enqueue --cwd /elsewhere"
  assert_equal "$status|$output" "2|no such directory: /elsewhere"
  assert_equal "$(job_states)" ""
  assert_equal "$(ls "$FAKE_HERDR_WORLD/workspaces" | tr '\n' ' ')" "w1 w2 "
  assert_missing "$FAKE_HERDR_WORLD/splits" "$FAKE_HERDR_WORLD/runs"
}

@test "--cwd shared by the first tab of two workspaces is refused rather than picked" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace w2 2 'Acme' "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace w3 3 'Acme bis' "$BATS_TEST_TMPDIR/projects/acme"
  run bash -c "echo x | '$DISPATCH' enqueue --cwd '$BATS_TEST_TMPDIR/projects/acme'"
  assert_equal "$status" 2
  assert_contains "$output" "several herdr workspaces have their first tab in"
  assert_equal "$(job_states)" ""
}

@test "--cwd finds a workspace whose tab 1 was closed and recreated, by its first tab" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace wA 2 'Acme' "/elsewhere"
  add_workspace wW 3 'Outis' "$BATS_TEST_TMPDIR/projects/acme"
  touch "$FAKE_HERDR_WORLD/first_tab_renumbered_wW"
  assert_equal "$("$DISPATCH" workspace-for "$BATS_TEST_TMPDIR/projects/acme")" "wW"
}

@test "--cwd is refused when a workspace cannot be read, rather than resolved among the others" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace w2 2 'Acme' "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace w3 3 'Acme bis' "$BATS_TEST_TMPDIR/projects/acme"
  touch "$FAKE_HERDR_WORLD/unreadable_w2"
  run bash -c "echo x | '$DISPATCH' enqueue --cwd '$BATS_TEST_TMPDIR/projects/acme'"
  assert_equal "$status" 1
  assert_contains "$output" "unreadable first tab of herdr workspace w2"
  assert_equal "$(job_states)" ""
}

add_claude_in() {
  add_agent "$1" "${1%%:*}" "$3"
  echo "$2" > "$FAKE_HERDR_WORLD/agents/$1/cwd"
}

@test "--home-cwd sends to the Claude of Home running in that path, after a /clear" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme" "$BATS_TEST_TMPDIR/projects/other"
  add_workspace wA 1 '🏠 Home' "$HOME"
  add_claude_in wA:p5 "$BATS_TEST_TMPDIR/projects/acme" working
  printf 'From ags' | "$DISPATCH" enqueue --home-cwd "$BATS_TEST_TMPDIR/projects/other/../acme" > /dev/null
  sleep 2
  assert_equal "$(prompts_of wA:p5)" ""
  set_status wA:p5 idle
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f2-4)" "wA	wA:p5	sent"
  assert_equal "$(prompts_of wA:p5)" "idle|/clear
idle|From ags"
  assert_missing "$FAKE_HERDR_WORLD/splits" "$FAKE_HERDR_WORLD/runs"
}

@test "--home-cwd never targets a Claude outside Home, a named agent or another agent, and starts none" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace wA 1 '🏠 Home' "$HOME"
  add_workspace wB 2 'Acme' "$BATS_TEST_TMPDIR/projects/acme"
  add_claude_in wB:p1 "$BATS_TEST_TMPDIR/projects/acme" idle
  add_claude_in wA:p7 "$BATS_TEST_TMPDIR/projects/acme" idle
  echo codex > "$FAKE_HERDR_WORLD/agents/wA:p7/kind"
  add_claude_in wA:p8 "$BATS_TEST_TMPDIR/projects/acme" idle
  echo acme-main > "$FAKE_HERDR_WORLD/agents/wA:p8/name"
  run bash -c "echo x | '$DISPATCH' enqueue --home-cwd '$BATS_TEST_TMPDIR/projects/acme'"
  assert_equal "$status" 2
  assert_contains "$output" "no Claude of Home runs in"
  assert_equal "$(job_states)" ""
  assert_missing "$FAKE_HERDR_WORLD/splits" "$FAKE_HERDR_WORLD/runs"
}

@test "--home-cwd with two Claude of Home in that path is refused rather than picked" {
  mkdir -p "$BATS_TEST_TMPDIR/projects/acme"
  add_workspace wA 1 '🏠 Home' "$HOME"
  add_claude_in wA:p5 "$BATS_TEST_TMPDIR/projects/acme" idle
  add_claude_in wA:p6 "$BATS_TEST_TMPDIR/projects/acme" idle
  run bash -c "echo x | '$DISPATCH' enqueue --home-cwd '$BATS_TEST_TMPDIR/projects/acme'"
  assert_equal "$status" 2
  assert_contains "$output" "several Claude of Home run in"
  assert_equal "$(job_states)" ""
}

@test "--home-cwd combined with another target, a pane or a label is refused without a job" {
  run bash -c "echo x | '$DISPATCH' enqueue --home-cwd /tmp --cwd /tmp"
  assert_equal "$status" 2
  run bash -c "echo x | '$DISPATCH' enqueue --home-cwd /tmp --pane wA:p1"
  assert_equal "$status" 2
  run bash -c "echo x | '$DISPATCH' enqueue --home-cwd /tmp --label Acme"
  assert_equal "$status" 2
  assert_equal "$(job_states)" ""
}

@test "a job of an unknown format is marked failed, never sent" {
  add_agent home-main w1 idle
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/locks/home-main"
  echo $$ > "$HERDR_DISPATCH_STATE_DIR/locks/home-main/pid"
  enqueue_main w1 '~' "From a newer copy"
  job="$(ls -d "$HERDR_DISPATCH_STATE_DIR"/jobs/*)"
  echo 3 > "$job/format"
  rm -rf "$HERDR_DISPATCH_STATE_DIR/locks/home-main"
  "$DISPATCH" run home-main
  assert_equal "$(job_states)" "failed "
  assert_equal "$(prompts_of home-main)" ""
  assert_contains "$(dispatch_status | cut -f5)" "job format 3 unknown to herdr-dispatch"
}

@test "two copies of the script on the same state send to the same agent one after the other" {
  mkdir -p "$BATS_TEST_TMPDIR/heraldr"
  cp "$REPO_ROOT/bin/herdr-dispatch" "$BATS_TEST_TMPDIR/heraldr/herdr-dispatch"
  add_agent home-main w1 working
  echo 2 > "$FAKE_HERDR_WORLD/agents/home-main/turn_seconds"
  printf 'From ags' | "$DISPATCH" enqueue --workspace w1 --label '~' > /dev/null
  sleep 1.1
  printf 'From the iPhone' | "$BATS_TEST_TMPDIR/heraldr/herdr-dispatch" enqueue --workspace w1 --label '~' > /dev/null
  set_status home-main idle
  wait_until 40 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|From ags
idle|/clear
idle|From the iPhone"
}

@test "status and version print only machine-readable lines on stdout" {
  add_agent wB:pG wB working
  printf 'x' | "$DISPATCH" enqueue --workspace wB --pane wB:pG > /dev/null
  run bash -c "'$DISPATCH' status 2> /dev/null"
  assert_equal "$(printf '%s\n' "$output" | awk -F '\t' '{ print NF }')" "7"
  assert_equal "$("$DISPATCH" version)" "herdr-dispatch 1.3.0
job-format 2
protocol 1"
}

tab_world() {
  mkdir -p "$HOME/work/acme" "$HOME/work/lonely"
  add_workspace w1 1 '🏠 Home' "$HOME"
  add_workspace wA 2 'Acme' "$HOME/work/acme"
}

tabs_created() {
  cat "$FAKE_HERDR_WORLD/tabs" 2> /dev/null || true
}

real_path() {
  (cd "$1" && pwd -P)
}

@test "a new tab for a clone that has a workspace opens there, its Claude in the clone" {
  tab_world
  printf 'Triage acme#12' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(tabs_created)" "wA	review-acme-12	$(real_path "$HOME/work/acme")"
  assert_equal "$(cat "$FAKE_HERDR_WORLD/pane_labels")" "wA:p10	review-acme-12"
  assert_equal "$(starts)" "wA:p10 --dangerously-skip-permissions --remote-control review-acme-12"
  assert_equal "$(prompts_of review-acme-12)" "idle|Triage acme#12"
}

@test "a new tab for a clone without workspace opens in Home, its Claude in the clone" {
  tab_world
  printf 'Triage lonely#3' | "$DISPATCH" enqueue --new-tab review-lonely-3 --cwd "$HOME/work/lonely" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(tabs_created)" "w1	review-lonely-3	$(real_path "$HOME/work/lonely")"
  assert_equal "$(prompts_of review-lonely-3)" "idle|Triage lonely#3"
}

@test "a new tab without cwd opens in Home, its Claude in the home directory" {
  tab_world
  printf 'Triage far#5' | "$DISPATCH" enqueue --new-tab review-far-5 > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(tabs_created)" "w1	review-far-5	$(real_path "$HOME")"
  assert_equal "$(prompts_of review-far-5)" "idle|Triage far#5"
}

@test "a new tab whose Claude still runs gets the prompt in its context, without a second tab" {
  tab_world
  add_agent review-acme-12 wA idle
  printf 'Requested again' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(tabs_created)|$(starts)" "|"
  assert_equal "$(prompts_of review-acme-12)" "idle|Requested again"
}

@test "a new tab that herdr cannot create leaves the job failed" {
  tab_world
  touch "$FAKE_HERDR_WORLD/tab_create_error"
  printf 'Triage acme#12' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "failed " ]]'
  assert_contains "$(dispatch_status | cut -f5)" "tab create:"
  assert_equal "$(starts)" ""
}

@test "a new tab whose Claude never gets ready leaves the job failed" {
  export HERDR_DISPATCH_START_TIMEOUT_MS=5000
  tab_world
  echo agent_not_ready > "$FAKE_HERDR_WORLD/start_error"
  printf 'Triage acme#12' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  wait_until 15 '[[ "$(job_states)" == "failed " ]]'
  assert_contains "$(dispatch_status | cut -f5)" "Claude not ready in the new tab review-acme-12"
  assert_equal "$(prompts_of review-acme-12)" ""
}

@test "a new tab refuses another target, a bad name or a missing directory" {
  tab_world
  run bash -c "echo x | '$DISPATCH' enqueue --new-tab review-acme-12 --workspace wA"
  assert_equal "$status" 2
  run bash -c "echo x | '$DISPATCH' enqueue --new-tab 'Review Acme'"
  assert_equal "$status|$output" "2|invalid tab name: Review Acme"
  run bash -c "echo x | '$DISPATCH' enqueue --new-tab review-x-1 --cwd '$HOME/work/nowhere'"
  assert_equal "$status" 2
  assert_equal "$(job_states)" ""
}

on_account() {
  mkdir -p "$HOME/$2/sessions"
  printf '{"pid":1,"sessionId":"%s"}\n' "$(cat "$FAKE_HERDR_WORLD/agents/$1/session")" > "$HOME/$2/sessions/$(printf '%s' "$1" | tr ':' '_').json"
}

superdocu_world() {
  tab_world
  mkdir -p "$HOME/work/superdocu" "$HOME/work/superdocu-worktrees/feature"
  add_workspace wS 3 'Superdocu' "$HOME/work/superdocu"
}

@test "a Claude started in a Superdocu folder runs on the Superdocu account, elsewhere on the global one" {
  superdocu_world
  printf 'Triage superdocu#7' | "$DISPATCH" enqueue --new-tab review-superdocu-7 --cwd "$HOME/work/superdocu-worktrees/feature" > /dev/null
  printf 'Triage acme#12' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  printf 'Cold request' | "$DISPATCH" enqueue --workspace wS --label Superdocu > /dev/null
  wait_until 20 '[[ "$(job_states)" == "sent sent sent " ]]'
  assert_equal "$(accounts | sort)" "w1:p10 ~/.claude-superdocu
wA:p11 global
wS:p2 ~/.claude-superdocu"
  assert_equal "$(prompts_of review-superdocu-7)|$(prompts_of review-acme-12)" "idle|Triage superdocu#7|idle|Triage acme#12"
}

@test "a running Claude on the account of its folder is reused, even after a /clear" {
  superdocu_world
  printf 'First' | "$DISPATCH" enqueue --workspace wS --label Superdocu > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  wait_until 10 '[[ ! -e "$FAKE_HERDR_WORLD/agents/superdocu-main/turn" ]]'
  set_status superdocu-main idle
  printf 'Second' | "$DISPATCH" enqueue --workspace wS --label Superdocu > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(starts | wc -l | tr -d ' ')" "1"
  assert_equal "$(prompts_of superdocu-main)" "idle|/clear
idle|First
idle|/clear
idle|Second"
}

@test "a -main or a tab Claude on the wrong account is not reused: it loses its name and a new Claude takes it" {
  superdocu_world
  add_agent superdocu-main wS idle
  on_account superdocu-main .claude
  add_agent review-acme-12 wA idle
  on_account review-acme-12 .claude-superdocu
  printf 'For Superdocu' | "$DISPATCH" enqueue --workspace wS --label Superdocu > /dev/null
  printf 'For Acme' | "$DISPATCH" enqueue --new-tab review-acme-12 --cwd "$HOME/work/acme" > /dev/null
  wait_until 20 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(accounts | sort)" "wA:p10 global
wS:p2 ~/.claude-superdocu"
  assert_equal "$(prompts_of wS:p1)$(prompts_of wA:p1)" ""
  assert_equal "$(prompts_of superdocu-main)|$(prompts_of review-acme-12)" "idle|/clear
idle|For Superdocu|idle|For Acme"
}

@test "a Claude whose session no account knows is reused, rather than replaced on every send" {
  superdocu_world
  add_agent superdocu-main wS idle
  printf 'Unknown account' | "$DISPATCH" enqueue --workspace wS --label Superdocu > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(starts)" ""
  assert_equal "$(prompts_of superdocu-main)" "idle|/clear
idle|Unknown account"
}

@test "a pane whose Claude runs on another account than its folder receives nothing" {
  superdocu_world
  add_claude_in wS:p5 "$HOME/work/superdocu" idle
  on_account wS:p5 .claude
  add_claude_in wS:p6 "$HOME/work/superdocu" idle
  on_account wS:p6 .claude-superdocu
  printf 'Wrong account' | "$DISPATCH" enqueue --workspace wS --pane wS:p5 > /dev/null
  printf 'Right account' | "$DISPATCH" enqueue --workspace wS --pane wS:p6 > /dev/null
  wait_until 15 '[[ "$(job_states)" == "failed sent " ]]'
  assert_contains "$(dispatch_status | head -n 1 | cut -f5)" "pane wS:p5 runs Claude on $HOME/.claude, its folder"
  assert_equal "$(prompts_of wS:p5)|$(prompts_of wS:p6)|$(starts)" "|idle|/clear
idle|Right account|"
}

@test "start-main starts the missing -main of a workspace once, then keeps it" {
  add_workspace wH 6 '📯 Heraldr'
  run "$DISPATCH" start-main --workspace wH --dry-run
  assert_equal "$status|$output|$(starts)" "0|would start heraldr-main|"
  run "$DISPATCH" start-main --workspace wH
  assert_equal "$status|$output|$(starts | cut -d' ' -f1)" "0|started heraldr-main|wH:p2"
  run "$DISPATCH" start-main --workspace wH
  assert_equal "$status|$output|$(starts | wc -l | tr -d ' ')" "0|kept heraldr-main|1"
}

@test "start-main starts the -main in the first tab of a workspace whose tab 1 was recreated" {
  add_workspace wS 6 'Navette' /work/navette
  touch "$FAKE_HERDR_WORLD/first_tab_renumbered_wS"
  run "$DISPATCH" start-main --workspace wS
  assert_equal "$status|$output" "0|started navette-main"
  assert_equal "$(cat "$FAKE_HERDR_WORLD/splits")" "pane split wS:p1 --direction down --cwd /work/navette --no-focus"
}

@test "a copy of the script outside the dotfiles starts a missing -main through the dclaude of ~/.bin" {
  mkdir -p "$BATS_TEST_TMPDIR/heraldr" "$HOME/.bin"
  cp "$REPO_ROOT/bin/herdr-dispatch" "$BATS_TEST_TMPDIR/heraldr/herdr-dispatch"
  ln -s "$REPO_ROOT/bin/dclaude" "$HOME/.bin/dclaude"
  printf 'From the iPhone' | "$BATS_TEST_TMPDIR/heraldr/herdr-dispatch" enqueue --workspace w1 --label '~' > /dev/null
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(starts)" "w1:p2 --dangerously-skip-permissions --remote-control home—main"
}

sent_job() {
  add_agent wB:pG wB idle
  printf 'Question' | "$DISPATCH" enqueue --workspace wB --pane wB:pG --keep-context
}

@test "an answer stored for a job is read back as written and marks the job answered" {
  job="$(sent_job)"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f6,7)" "	send"
  printf 'Short summary\n\nThe **full** answer\n' | "$DISPATCH" answer "$job"
  assert_equal "$("$DISPATCH" read-answer "$job")" "Short summary

The **full** answer"
  assert_equal "$(dispatch_status | cut -f1,4,6,7)" "$job	sent	answered	send"
}

@test "an answer runs the answered hook with the job, and its failure keeps the answer" {
  job="$(sent_job)"
  mkdir -p "$HERDR_DISPATCH_STATE_DIR/hooks"
  cat > "$HERDR_DISPATCH_STATE_DIR/hooks/answered" << 'HOOK'
#!/usr/bin/env bash
echo "$1 $(cat "$HERDR_DISPATCH_JOB_DIR/agent") $(head -n 1 "$HERDR_DISPATCH_JOB_DIR/answer")" >> "$BATS_TEST_TMPDIR/hooked"
exit "${HOOK_STATUS:-0}"
HOOK
  chmod +x "$HERDR_DISPATCH_STATE_DIR/hooks/answered"
  run bash -c "printf 'Done\n\nDetails' | '$DISPATCH' answer $job"
  assert_equal "$status|$output|$(cat "$BATS_TEST_TMPDIR/hooked")" "0||$job wB:pG Done"
  run bash -c "printf 'Again\n' | HOOK_STATUS=1 '$DISPATCH' answer $job"
  assert_equal "$status|$("$DISPATCH" read-answer "$job")" "0|Again"
  assert_contains "$output" "answer kept, answered hook failed"
}

@test "an answer without summary, for an unknown or malformed job, or missing, is refused" {
  job="$(sent_job)"
  run bash -c "printf '\nNo summary' | '$DISPATCH' answer $job"
  assert_equal "$status|$output" "2|empty answer or no summary on the first line"
  run bash -c "printf 'x' | '$DISPATCH' answer 20990101000000-000000000001-deadbeef"
  assert_equal "$status|$output" "2|unknown job: 20990101000000-000000000001-deadbeef"
  run bash -c "printf 'x' | '$DISPATCH' answer ../../etc"
  assert_equal "$status|$output" "2|invalid job id: ../../etc"
  run "$DISPATCH" read-answer "$job"
  assert_equal "$status|$output" "2|no answer for $job"
}

@test "an answered job is kept a week after its answer, not an hour after its send" {
  job="$(sent_job)"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  printf 'Answer\n' | "$DISPATCH" answer "$job"
  touch -t "$(date -v-2H +%Y%m%d%H%M)" "$HERDR_DISPATCH_STATE_DIR/jobs/$job/state"
  touch -t "$(date -v-6d +%Y%m%d%H%M)" "$HERDR_DISPATCH_STATE_DIR/jobs/$job/answer"
  assert_equal "$(dispatch_status | cut -f1)" "$job"
  touch -t "$(date -v-8d +%Y%m%d%H%M)" "$HERDR_DISPATCH_STATE_DIR/jobs/$job/answer"
  assert_equal "$(dispatch_status)" ""
}

@test "a queued start starts the missing -main without sending it anything, shown as a start in status" {
  add_workspace wH 6 'Heraldr'
  run "$DISPATCH" enqueue --workspace wH --label Heraldr --start
  assert_equal "$status" 0
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  assert_equal "$(dispatch_status | cut -f1,3,4,7)" "$output	heraldr-main	sent	start"
  assert_equal "$(starts | cut -d' ' -f1)|$(prompts_of heraldr-main)" "wH:p2|"
}

@test "a queued start waits behind a send to the -main and leaves a running -main as is" {
  add_agent home-main w1 working
  enqueue_main w1 '~' "Running request"
  sleep 1.1
  "$DISPATCH" enqueue --workspace w1 --label '~' --start > /dev/null
  sleep 2
  assert_equal "$(job_states)" "queued queued "
  set_status home-main idle
  wait_until 15 '[[ "$(job_states)" == "sent sent " ]]'
  assert_equal "$(dispatch_status | cut -f7 | tr '\n' ' ')|$(starts)" "send start |"
  assert_equal "$(prompts_of home-main)" "idle|/clear
idle|Running request"
}

@test "a start of anything but a -main is refused without a job" {
  for target in "--pane wB:pG" "--keep-context" "--home-cwd /tmp"; do
    run bash -c "'$DISPATCH' enqueue --workspace wB --start $target"
    assert_equal "$status" 2
  done
  run "$DISPATCH" enqueue --new-tab demo --start
  assert_equal "$status" 2
  assert_equal "$(job_states)" ""
}

@test "a job whose error holds bytes invalid in UTF-8 shows in status as valid UTF-8" {
  job="$(sent_job)"
  wait_until 15 '[[ "$(job_states)" == "sent " ]]'
  printf 'pane run: $'"'"'Acme\xe2\\200\\224main'"'"'' > "$HERDR_DISPATCH_STATE_DIR/jobs/$job/error"
  run env LC_ALL=en_US.UTF-8 "$DISPATCH" status
  assert_equal "$status|$(printf '%s\n' "$output" | LC_ALL=en_US.UTF-8 cut -f1,5)" "0|$job	$(printf 'pane run: $'"'"'Acme\xef\xbf\xbd\\200\\224main'"'"'')"
}
