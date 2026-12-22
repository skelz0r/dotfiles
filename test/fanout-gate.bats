#!/usr/bin/env bats
#
# fanout-gate caps the sessions of a fan-out active at once: a bug
# either lets fifty sessions start together again, slowing every CI of
# the machine, or holds the rest of a batch forever, both unnoticed
# until someone looks at the tabs.
#

load helpers

setup() {
  local jq_path
  jq_path="$(command -v jq)"
  setup_sandbox
  export FANOUT_GATE_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export FANOUT_GATE_POLL_SECONDS=0.1
  export FANOUT_GATE_PROBE_SECONDS=0
  unset FANOUT_GATE_LIMIT FANOUT_GATE_IDLE_GRACE FANOUT_GATE_MAX_HOLD HERDR_PANE_ID
  GATE="$REPO_ROOT/bin/fanout-gate"
  WORK="$BATS_TEST_TMPDIR/work"
  mkdir -p "$WORK"
  ln -s "$jq_path" "$STUB_DIR/jq"
  stub herdr "if [[ \"\$2\" == list ]]; then cat \"$WORK/panes.json\" 2> /dev/null; exit 0; fi; pane=\"\$3\"; state=\"\$(cat \"$WORK/agent-\$pane\" 2> /dev/null || echo working)\"; printf '{\"result\":{\"pane\":{\"agent_status\":\"%s\"}}}\n' \"\$state\""
  stub ci-slot "cat \"$WORK/ci-slot-status\" 2> /dev/null || true"
}

teardown() {
  pkill -f "$WORK" 2> /dev/null || true
  sleep 0.2
  pkill -9 -f "$WORK" 2> /dev/null || true
}

session() {
  local name="$1"
  shift
  mkdir -p "$WORK/wt-$name"
  HERDR_PANE_ID="pane-$name" "$GATE" run -n "$name" "$@" -- bash -c "cd $WORK/wt-$name; touch $WORK/$name.started; until [ -f $WORK/done-$name ]; do sleep 0.05; done" 2> "$WORK/$name.err" &
  echo "$!" > "$WORK/$name.pid"
}

wait_for() {
  local tries=0
  until [[ -e "$1" ]]; do
    tries=$((tries + 1))
    if [[ "$tries" -gt 600 ]]; then
      echo "timed out waiting for: $1"
      "$GATE" status || true
      return 1
    fi
    sleep 0.05
  done
}

wait_for_output() {
  local tries=0
  until "${@:2}" 2> /dev/null | grep -qF "$1"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 300 ]] || { echo "never seen: $1"; "$GATE" status; return 1; }
    sleep 0.1
  done
}

stays_absent() {
  sleep 1
  [[ ! -e "$1" ]]
}

queued() {
  local tries=0
  until "$GATE" status | sed -n '/^waiting:/,$p' | grep -Eq " $1(  \[.*\])?\$"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { echo "$1 never queued"; "$GATE" status; return 1; }
    sleep 0.05
  done
}

@test "ten sessions of a fan-out start at once, the eleventh waits" {
  local index
  export FANOUT_GATE_POLL_SECONDS=1 FANOUT_GATE_PROBE_SECONDS=60
  for index in 1 2 3 4 5 6 7 8 9 10; do
    session "s$index"
  done
  for index in 1 2 3 4 5 6 7 8 9 10; do
    wait_for "$WORK/s$index.started"
  done
  session s11
  queued s11
  stays_absent "$WORK/s11.started"
  wait_for_output "queued, 1 in line, 10/10 sessions active" cat "$WORK/s11.err"
}

@test "a waiting session starts as soon as an active one ends" {
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  stays_absent "$WORK/b.started"
  touch "$WORK/done-a"
  wait_for "$WORK/b.started"
}

@test "a session that crashes gives its slot back" {
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  queued b
  kill -9 "$(cat "$WORK/a.pid")"
  wait_for "$WORK/b.started"
}

@test "waiting sessions start in the order they were launched" {
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  queued b
  session c --limit 1
  queued c
  touch "$WORK/done-a"
  wait_for "$WORK/b.started"
  stays_absent "$WORK/c.started"
}

six_active_and_five_low_limits_waiting() {
  local index
  for index in 1 2 3 4 5 6; do
    session "active$index" --limit 10
    wait_for "$WORK/active$index.started"
  done
  for index in 1 2 3 4 5; do
    session "low$index" --limit 4
    queued "low$index"
  done
}

@test "sessions held by their own low limit let a higher limit behind them start" {
  export FANOUT_GATE_POLL_SECONDS=1 FANOUT_GATE_PROBE_SECONDS=60
  six_active_and_five_low_limits_waiting
  session high --limit 10
  wait_for "$WORK/high.started"
  [[ ! -e "$WORK/low1.started" ]]
  assert_contains "$("$GATE" status)" "low1  [starts below 4 active]"
  wait_for_output "queued, 1 in line, 6/4 sessions active, starts below 4" cat "$WORK/low1.err"
}

@test "sessions trying at the same time never exceed the limit of the admitted ones" {
  local index tries=0
  export FANOUT_GATE_POLL_SECONDS=1 FANOUT_GATE_PROBE_SECONDS=60
  six_active_and_five_low_limits_waiting
  for index in 1 2 3 4 5 6 7 8; do
    session "high$index" --limit 10
  done
  until [[ "$(cat "$WORK"/high*.err | grep -c "10/10 sessions active")" -ge 4 ]]; do
    tries=$((tries + 1))
    [[ "$tries" -lt 300 ]] || { "$GATE" status; return 1; }
    sleep 0.1
  done
  sleep 1
  [ "$(find "$WORK" -name 'high*.started' | wc -l)" -eq 4 ]
  [ "$(find "$WORK" -name 'low*.started' | wc -l)" -eq 0 ]
  assert_contains "$("$GATE" status)" "active: 10"
}

@test "a session limited to 4 starts as soon as fewer than 4 are active, before those behind it" {
  local index
  for index in 1 2 3 4; do
    session "active$index" --limit 10
    wait_for "$WORK/active$index.started"
  done
  FANOUT_GATE_POLL_SECONDS=4 session low --limit 4
  wait_for_output "4/4 sessions active, starts below 4" cat "$WORK/low.err"
  kill -STOP "$(cat "$WORK/low.pid")"
  touch "$WORK/done-active1"
  wait_for_output "active: 3" "$GATE" status
  session high --limit 10
  queued high
  stays_absent "$WORK/high.started"
  kill -CONT "$(cat "$WORK/low.pid")"
  wait_for "$WORK/low.started"
  wait_for "$WORK/high.started"
}

@test "a session closed while waiting leaves the line" {
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  queued b
  session c --limit 1
  queued c
  kill "$(cat "$WORK/b.pid")"
  touch "$WORK/done-a"
  wait_for "$WORK/c.started"
}

@test "the limit is set by FANOUT_GATE_LIMIT" {
  export FANOUT_GATE_LIMIT=2
  session a
  session b
  wait_for "$WORK/a.started"
  wait_for "$WORK/b.started"
  session c
  stays_absent "$WORK/c.started"
}

@test "a session waiting on the user past the grace period stops holding the batch" {
  export FANOUT_GATE_IDLE_GRACE=1
  session a --limit 1
  wait_for "$WORK/a.started"
  echo idle > "$WORK/agent-pane-a"
  session b --limit 1
  wait_for "$WORK/b.started"
  [[ -e "$WORK/a.started" ]]
  assert_contains "$("$GATE" status)" "a  [released: idle]"
}

@test "a session idle while its local CI runs in ci-slot keeps its slot" {
  export FANOUT_GATE_IDLE_GRACE=1
  session a --limit 1
  wait_for "$WORK/a.started"
  echo idle > "$WORK/agent-pane-a"
  mkdir -p "$WORK/wt-a/spec"
  echo "    3     34s  pid 1       bulk   rspec  ($WORK/wt-a/spec)  [observed, declared 4]" > "$WORK/ci-slot-status"
  session b --limit 1
  sleep 2
  [[ ! -e "$WORK/b.started" ]]
  rm "$WORK/ci-slot-status"
  wait_for "$WORK/b.started"
}

main_checkout_with_worktree() {
  local repo="$1" worktree="$2"
  git init -q "$repo"
  git -C "$repo" -c user.name=test -c user.email=test@example.com commit -q --allow-empty -m init
  git -C "$repo" worktree add -q "$worktree"
  mkdir -p "$worktree/spec"
}

@test "a session idle in the main checkout is released while a CI runs in one of its worktrees" {
  export FANOUT_GATE_IDLE_GRACE=1
  main_checkout_with_worktree "$WORK/wt-a" "$WORK/wt-a/trees/topic"
  echo "    3     34s  pid 1       bulk   rspec  ($WORK/wt-a/trees/topic/spec)  [observed, declared 4]" > "$WORK/ci-slot-status"
  session a --limit 1
  wait_for "$WORK/a.started"
  echo idle > "$WORK/agent-pane-a"
  session b --limit 1
  wait_for "$WORK/b.started"
  assert_contains "$("$GATE" status)" "a  [released: idle]"
}

@test "a session idle in a worktree keeps its slot while a CI runs in that worktree" {
  export FANOUT_GATE_IDLE_GRACE=1
  main_checkout_with_worktree "$WORK/main" "$WORK/wt-a"
  echo "    3     34s  pid 1       bulk   rspec  ($WORK/wt-a/spec)  [observed, declared 4]" > "$WORK/ci-slot-status"
  session a --limit 1
  wait_for "$WORK/a.started"
  echo idle > "$WORK/agent-pane-a"
  session b --limit 1
  sleep 2
  [[ ! -e "$WORK/b.started" ]]
  rm "$WORK/ci-slot-status"
  wait_for "$WORK/b.started"
}

@test "a session back at work after its release counts again and holds back new ones" {
  export FANOUT_GATE_IDLE_GRACE=1
  session a --limit 1
  wait_for "$WORK/a.started"
  echo idle > "$WORK/agent-pane-a"
  session b --limit 1
  wait_for "$WORK/b.started"
  echo working > "$WORK/agent-pane-a"
  session c --limit 1
  stays_absent "$WORK/c.started"
  touch "$WORK/done-b"
  stays_absent "$WORK/c.started"
  touch "$WORK/done-a"
  wait_for "$WORK/c.started"
}

@test "a session busy past the longest hold stops holding the batch" {
  export FANOUT_GATE_MAX_HOLD=1
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  wait_for "$WORK/b.started"
}

@test "an unknown option is refused before queueing" {
  run "$GATE" run --bogus -- true
  [ "$status" -eq 2 ]
  assert_contains "$output" "unknown option"
}

panes() {
  local entry list=""
  for entry in "$@"; do
    echo "${entry#*=}" > "$WORK/agent-pane-${entry%%=*}"
    list+="${list:+,}{\"pane_id\":\"pane-${entry%%=*}\",\"agent_status\":\"${entry#*=}\"}"
  done
  printf '{"result":{"panes":[%s]}}\n' "$list" > "$WORK/panes.json"
}

@test "status keeps its format for the scripts that read it" {
  session a --limit 1
  wait_for "$WORK/a.started"
  session b --limit 1
  queued b
  run "$GATE" status
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 5 ]
  assert_equal "${lines[0]}" "active: 1"
  assert_equal "${lines[1]}" "sessions:"
  [[ "${lines[2]}" =~ ^\ +[0-9]+s\ \ pid\ [0-9]+\ +limit\ 1\ \ \ a$ ]]
  assert_equal "${lines[3]}" "waiting:"
  [[ "${lines[4]}" =~ ^\ +[0-9]+s\ \ pid\ [0-9]+\ +limit\ 1\ \ \ b\ \ \[starts\ below\ 1\ active\]$ ]]
}

@test "status -H says how many slots must free before the next start" {
  local name
  for name in a b c; do
    session "$name" --limit 3
    wait_for "$WORK/$name.started"
  done
  session d --limit 2
  queued d
  run "$GATE" status -H
  [ "$status" -eq 0 ]
  assert_contains "$output" "3 sessions active"
  assert_contains "$output" "Full: 2 slots must free before d starts"
}

@test "status -H lists the waiting sessions in the order they will start, not of arrival" {
  session a --limit 4
  wait_for "$WORK/a.started"
  session b --limit 4
  wait_for "$WORK/b.started"
  session low --limit 1
  queued low
  session high --limit 2
  queued high
  run "$GATE" status -H
  assert_contains "$output" "before high starts"
  [[ "$output" == *"after 1 freed"*high*"after 3 freed"*low* ]]
}

@test "status -H tells a working session from one that handed back and one that needs the user" {
  local name
  export FANOUT_GATE_PROBE_SECONDS=60
  for name in a b c; do
    session "$name"
    wait_for "$WORK/$name.started"
  done
  panes a=working b=done c=blocked
  run "$GATE" status -H
  [[ "$output" =~ working\ +[0-9]+s\ +\<\ [0-9hms]+\ \ a ]]
  [[ "$output" =~ handed\ back\ +[0-9]+s\ +[45]m[0-9]+s\ \ b ]]
  [[ "$output" =~ needs\ you\ +[0-9]+s\ +[45]m[0-9]+s\ \ c ]]
}

@test "status -H shows a session whose turn ended during its CI as in CI" {
  session a
  wait_for "$WORK/a.started"
  panes a=idle
  echo "    3     34s  pid 1       bulk   rspec  ($WORK/wt-a)" > "$WORK/ci-slot-status"
  run "$GATE" status -H
  assert_contains "$output" "1 in CI"
}

@test "status -H keeps a session that gave its slot back apart from the active ones" {
  export FANOUT_GATE_IDLE_GRACE=1
  session a --limit 1
  wait_for "$WORK/a.started"
  panes a=idle
  session b --limit 1
  wait_for "$WORK/b.started"
  run "$GATE" status -H
  assert_contains "$output" "Holding a slot (1)"
  assert_contains "$output" "Slot given back (1)"
  assert_contains "$output" "handed back  a"
}

@test "status -H --rows cuts long lists and says how many are left out" {
  local index
  export FANOUT_GATE_POLL_SECONDS=5 FANOUT_GATE_PROBE_SECONDS=60
  session a --limit 1
  wait_for "$WORK/a.started"
  for index in 1 2 3 4 5 6 7 8; do
    session "w$index" --limit 1
  done
  for index in 1 2 3 4 5 6 7 8; do
    queued "w$index"
  done
  run "$GATE" status -H --rows 14
  [ "${#lines[@]}" -le 14 ]
  [[ "$output" =~ \+[0-9]\ more ]]
}

lock_owner_is() {
  [[ "$(readlink "$FANOUT_GATE_STATE_DIR/lock")" == "$1" ]]
}

@test "a tab closed while its gate checks the other sessions blocks nobody" {
  local waiter tries=0
  session a --limit 1
  wait_for "$WORK/a.started"
  stub herdr "touch \"$WORK/checking\"; sleep 1; echo '{\"result\":{\"pane\":{\"agent_status\":\"working\"}}}'"
  session b --limit 1
  waiter="$(cat "$WORK/b.pid")"
  wait_for "$WORK/checking"
  until lock_owner_is "$waiter"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 200 ]] || { echo "b never held the lock"; return 1; }
    sleep 0.02
  done
  kill -HUP "$waiter"
  wait "$waiter" || true
  [[ ! -L "$FANOUT_GATE_STATE_DIR/lock" ]]
}

@test "every session behind a dead lock starts, none lost" {
  local index
  export FANOUT_GATE_POLL_SECONDS=0.5 FANOUT_GATE_PROBE_SECONDS=60
  bash -c 'exit 0' &
  local dead=$!
  wait "$dead"
  mkdir -p "$FANOUT_GATE_STATE_DIR"
  ln -s "$dead" "$FANOUT_GATE_STATE_DIR/lock"
  for index in 1 2 3 4 5 6 7 8; do
    session "s$index"
  done
  for index in 1 2 3 4 5 6 7 8; do
    wait_for "$WORK/s$index.started"
  done
}
