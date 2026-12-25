#!/usr/bin/env bats
#
# ci-slot shares the CPU between the local CI runs of every project: a
# bug either lets heavy steps pile up again or blocks every CI forever,
# both unnoticed until runs get slow or hang.
#

load helpers

setup() {
  ORIGINAL_PATH="$PATH"
  setup_sandbox
  export CI_SLOT_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export CI_SLOT_CAPACITY=10
  export CI_SLOT_MAX_LOAD=0
  export CI_SLOT_POLL_SECONDS=0.1
  unset CI_SLOT_HELD
  SLOT="$REPO_ROOT/bin/ci-slot"
  WORK="$BATS_TEST_TMPDIR/work"
  mkdir -p "$WORK"
}

teardown() {
  touch "$WORK"/release-{a,b,c} 2> /dev/null || true
  pkill -f "$WORK" 2> /dev/null || true
  sleep 0.2
  pkill -9 -f "$WORK" 2> /dev/null || true
}

hold() {
  local name="$1" weight="$2"
  "$SLOT" run -w "$weight" -n "$name" -- bash -c "touch $WORK/$name.started; until [ -f $WORK/release-$name ]; do sleep 0.05; done" 2> "$WORK/$name.err" &
  echo "$!" > "$WORK/$name.pid"
}

explain_timeout() {
  echo "timed out waiting for: $1"
  "$SLOT" status 2>&1 || true
  local err
  for err in "$WORK"/*.err; do
    [[ -s "$err" ]] || continue
    echo "--- ${err##*/}"
    cat "$err"
  done
}

wait_for() {
  local tries=0
  until [[ -e "$1" ]]; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { explain_timeout "$1"; return 1; }
    sleep 0.05
  done
}

finishes_within() {
  local seconds="$1" pid tries=0
  shift
  "$@" > /dev/null 2>&1 &
  pid=$!
  while kill -0 "$pid" 2> /dev/null; do
    tries=$((tries + 1))
    if [[ "$tries" -gt $((seconds * 20)) ]]; then
      kill -9 "$pid" 2> /dev/null || true
      return 1
    fi
    sleep 0.05
  done
  wait "$pid"
}

wait_for_content() {
  local tries=0
  until [[ -s "$1" ]]; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { explain_timeout "$1 written"; return 1; }
    sleep 0.05
  done
}

queued() {
  local tries=0
  until "$SLOT" status | sed -n '/^waiting:/,$p' | grep -q " $1  ("; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { explain_timeout "$1 queued"; return 1; }
    sleep 0.05
  done
}

history() {
  cat "$CI_SLOT_STATE_DIR"/history-*.jsonl 2> /dev/null
}

history_shows() {
  local tries=0
  until history | grep -q "$1"; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { echo "history never showed $1:"; history; return 1; }
    sleep 0.05
  done
}

stays_absent() {
  sleep 1
  [[ ! -e "$1" ]]
}

@test "a step runs at once on a free machine and keeps the status of its command" {
  run "$SLOT" run -w 4 -- bash -c 'echo done; exit 3'
  [ "$status" -eq 3 ]
  [[ "$output" == *done* ]]
}

@test "steps that fit together run at the same time" {
  hold a 4
  wait_for "$WORK/a.started"
  hold b 6
  wait_for "$WORK/b.started"
}

@test "a step that does not fit waits for the room to be given back" {
  hold a 6
  wait_for "$WORK/a.started"
  hold b 6
  stays_absent "$WORK/b.started"
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
}

@test "a heavy step waiting first is not overtaken by a lighter one arriving later" {
  hold a 6
  wait_for "$WORK/a.started"
  hold b 8
  queued b
  hold c 3
  stays_absent "$WORK/c.started"
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
  stays_absent "$WORK/c.started"
  touch "$WORK/release-b"
  wait_for "$WORK/c.started"
}

hold_as() {
  local name="$1" weight="$2"
  shift 2
  "$SLOT" run -w "$weight" -n "$name" "$@" -- bash -c "touch $WORK/$name.started; until [ -f $WORK/release-$name ]; do sleep 0.05; done" 2> "$WORK/$name.err" &
}

@test "a merge commit's step arriving after waiting feature steps starts before them" {
  hold a 10
  wait_for "$WORK/a.started"
  hold b 6
  queued b
  hold_as c 6 --priority merge
  queued c
  touch "$WORK/release-a"
  wait_for "$WORK/c.started"
  stays_absent "$WORK/b.started"
  touch "$WORK/release-c"
  wait_for "$WORK/b.started"
}

@test "every step of a local CI inherits the class set once in its environment" {
  hold a 10
  wait_for "$WORK/a.started"
  hold b 6
  queued b
  CI_SLOT_PRIORITY=high hold_as c 6
  queued c
  "$SLOT" status | grep -q "high   c  ("
  touch "$WORK/release-a"
  wait_for "$WORK/c.started"
  stays_absent "$WORK/b.started"
}

@test "steps of the same class keep their arrival order" {
  hold a 10
  wait_for "$WORK/a.started"
  hold_as b 6 --priority high
  queued b
  hold_as c 6 --priority high
  queued c
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
  stays_absent "$WORK/c.started"
}

@test "a bulk step that waited long enough goes ahead of a normal step arriving after it" {
  export CI_SLOT_AGING=1
  hold a 10
  wait_for "$WORK/a.started"
  hold_as b 6 --priority bulk
  queued b
  sleep 1.5
  hold c 6
  queued c
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
  stays_absent "$WORK/c.started"
}

@test "a bulk step never ages past high into the merge class" {
  export CI_SLOT_AGING=1
  hold a 10
  wait_for "$WORK/a.started"
  hold_as b 6 --priority bulk
  queued b
  hold_as c 6 --priority merge
  queued c
  sleep 3
  touch "$WORK/release-a"
  wait_for "$WORK/c.started"
  stays_absent "$WORK/b.started"
}

@test "a step queued by a version without priorities is still served first" {
  hold a 10
  wait_for "$WORK/a.started"
  bash -c "sleep 30" &
  local legacy_pid=$!
  printf 'pid=%s\nweight=6\nname=legacy\nsince=%s\ncwd=%s\n' "$legacy_pid" "$(date +%s)" "$WORK" > "$CI_SLOT_STATE_DIR/queue/000000000001"
  hold_as b 6 --priority merge
  queued b
  "$SLOT" status | grep -q "legacy legacy  ("
  touch "$WORK/release-a"
  stays_absent "$WORK/b.started"
  kill "$legacy_pid"
  wait_for "$WORK/b.started"
}

@test "an unknown priority is a usage error" {
  run "$SLOT" run --priority urgent -- true
  [ "$status" -eq 2 ]
  [[ "$output" == *"merge high normal bulk"* ]]
}

@test "the history records the class each step asked for" {
  "$SLOT" run --priority bulk -- true
  history | grep -q '"priority":"bulk"'
}

@test "a step heavier than the whole capacity runs alone instead of waiting forever" {
  run "$SLOT" run -w 50 -- true
  [ "$status" -eq 0 ]
}

@test "the room of a killed run is given back" {
  hold a 10
  wait_for "$WORK/a.started"
  kill -9 "$(cat "$WORK/a.pid")"
  hold b 10
  wait_for "$WORK/b.started"
}

@test "a step stops waiting once the queue it waits in was deleted" {
  hold a 10
  wait_for "$WORK/a.started"
  "$SLOT" run -w 10 -n b -- touch "$WORK/b.started" 2> "$WORK/b.err" &
  local waiter=$!
  queued b
  rm -rf "$CI_SLOT_STATE_DIR"
  local tries=0
  while kill -0 "$waiter" 2> /dev/null; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { kill -9 "$waiter"; return 1; }
    sleep 0.1
  done
  run wait "$waiter"
  [ "$status" -eq 1 ]
  grep -q "stops waiting" "$WORK/b.err"
  [[ ! -e "$WORK/b.started" ]]
}

@test "a step blocked on the lock does not hang once the queue was deleted" {
  mkdir -p "$CI_SLOT_STATE_DIR/lock"
  sleep 60 &
  local owner=$!
  touch "$CI_SLOT_STATE_DIR/lock/owner.$owner"
  "$SLOT" run -w 1 -n b -- touch "$WORK/b.started" 2> "$WORK/b.err" &
  local waiter=$! tries=0
  wait_for "$CI_SLOT_STATE_DIR/queue"
  rm -rf "$CI_SLOT_STATE_DIR"
  while kill -0 "$waiter" 2> /dev/null; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { kill -9 "$waiter" "$owner"; return 1; }
    sleep 0.1
  done
  kill "$owner"
  run wait "$waiter"
  [ "$status" -eq 1 ]
  grep -q "stops waiting" "$WORK/b.err"
  [[ ! -e "$WORK/b.started" ]]
  [[ ! -e "$CI_SLOT_STATE_DIR" ]]
}

@test "a lock left without its pid by a killed run does not block the next runs" {
  mkdir -p "$CI_SLOT_STATE_DIR/lock"
  finishes_within 10 "$SLOT" run -w 1 -- true
}

@test "a lock held by a run killed meanwhile does not block the next runs" {
  bash -c 'exit 0' &
  local dead=$!
  wait "$dead"
  mkdir -p "$CI_SLOT_STATE_DIR/lock"
  touch "$CI_SLOT_STATE_DIR/lock/owner.$dead"
  finishes_within 10 "$SLOT" run -w 1 -- true
}

@test "a run started from within another run does not wait for itself" {
  run "$SLOT" run -w 10 -- "$SLOT" run -w 10 -- echo nested
  [ "$status" -eq 0 ]
  [[ "$output" == *nested* ]]
}

@test "the wait file records when the wait started and when the room was acquired" {
  hold a 10
  wait_for "$WORK/a.started"
  "$SLOT" run -w 10 --wait-file "$WORK/wait" -- touch "$WORK/b.started" 2> /dev/null &
  wait_for_content "$WORK/wait"
  read -r started acquired < "$WORK/wait"
  [ -n "$started" ]
  [ -z "${acquired:-}" ]
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
  read -r started acquired < "$WORK/wait"
  [ "$acquired" -ge "$started" ]
}

@test "nothing new starts while the load of the machine is too high" {
  export CI_SLOT_MAX_LOAD=8
  stub sysctl 'case "$*" in *loadavg*) echo "{ 20.00 18.00 15.00 }" ;; *) echo 4 ;; esac'
  hold a 3
  wait_for "$WORK/a.started"
  hold b 2
  stays_absent "$WORK/b.started"
}

@test "a high load lets steps fill a quarter of the capacity, never one step at a time" {
  export CI_SLOT_MAX_LOAD=8
  stub sysctl 'case "$*" in *loadavg*) echo "{ 20.00 18.00 15.00 }" ;; *) echo 4 ;; esac'
  hold a 1
  wait_for "$WORK/a.started"
  hold b 1
  wait_for "$WORK/b.started"
  hold c 1
  wait_for "$WORK/c.started"
}

@test "a high load never blocks a step when nothing else runs" {
  export CI_SLOT_MAX_LOAD=8
  stub sysctl 'case "$*" in *loadavg*) echo "{ 20.00 18.00 15.00 }" ;; *) echo 4 ;; esac'
  run "$SLOT" run -w 2 -- true
  [ "$status" -eq 0 ]
}

@test "status answers at once while another run holds the lock" {
  sleep 60 &
  local holder=$!
  mkdir -p "$CI_SLOT_STATE_DIR/lock"
  touch "$CI_SLOT_STATE_DIR/lock/owner.$holder"
  finishes_within 5 "$SLOT" status
  kill "$holder"
}

@test "status hides the runs that died without giving their room back" {
  hold a 4
  wait_for "$WORK/a.started"
  kill -9 "$(cat "$WORK/a.pid")"
  run "$SLOT" status
  [[ "$output" == *"in use: 0"* ]]
  [[ "$output" != *" a  ("* ]]
}

@test "a run that fails before waiting leaves no room taken" {
  run "$SLOT" run -w x -- true
  [ "$status" -eq 2 ]
  run "$SLOT" status
  [[ "$output" == *"in use: 0"* ]]
}

@test "runs started at the same instant all run their command" {
  for round in 1 2 3 4 5; do
    for run in $(seq 12); do
      "$SLOT" run -w 1 -- touch "$WORK/ran-$round-$run" 2> "$WORK/run-$round-$run.err" &
    done
    wait
  done
  [ "$(ls "$WORK" | grep -c '^ran-')" -eq 60 ] || { explain_timeout "60 runs"; return 1; }
}

@test "forty runs waiting together fill the free room within seconds" {
  export CI_SLOT_CAPACITY=28
  export CI_SLOT_POLL_SECONDS=1
  crowd() {
    local run
    for run in $(seq 40); do
      "$SLOT" run -w 1 -- sleep 2 2> /dev/null &
    done
    wait
  }
  finishes_within 30 crowd
}

machine_load() {
  stub sysctl "case \"\$*\" in *loadavg*) echo \"{ $1 $1 $1 }\" ;; *) echo 4 ;; esac"
}

busy() {
  "$SLOT" run -w 10 -n light "$@" -- bash -c 'i=0; while ((i < 200000)); do i=$((i + 1)); done' 2> /dev/null
}

last_admitted_weight() {
  history | tail -n 1 | sed 's/.*"weight":\([0-9]*\).*/\1/'
}

busy_until_admitted_by_use() {
  local runs=0
  until busy && [[ "$(last_admitted_weight)" -lt 10 ]]; do
    runs=$((runs + 1))
    [[ "$runs" -lt 12 ]] || { echo "never admitted below 10 after $runs runs:"; history; return 1; }
  done
}

hold_light() {
  "$SLOT" run -w 10 -n light "$@" -- bash -c "touch $WORK/light.started; until [ -f $WORK/release-a ]; do sleep 0.05; done" 2> "$WORK/light.err" &
}

@test "a step that used less than it declared is admitted by what it really used" {
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 0.50
  busy_until_admitted_by_use
  hold_light
  wait_for "$WORK/light.started"
  hold b 6
  wait_for "$WORK/b.started"
  run "$SLOT" status
  [[ "$output" == *"declared 10"* ]]
}

@test "a step is not admitted below its declared weight before it was seen running" {
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 0.50
  busy
  hold_light
  wait_for "$WORK/light.started"
  hold b 6
  stays_absent "$WORK/b.started"
}

@test "a step that only holds the room while its work runs elsewhere keeps its declared weight" {
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 0.50
  for run in 1 2 3; do
    "$SLOT" run -w 10 -n light -- sleep 0.3 2> /dev/null
  done
  hold_light
  wait_for "$WORK/light.started"
  hold b 6
  stays_absent "$WORK/b.started"
}

@test "a step run with --declared keeps its declared weight whatever it used" {
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 0.50
  busy; busy; busy
  hold_light --declared
  wait_for "$WORK/light.started"
  hold b 6
  stays_absent "$WORK/b.started"
}

wide() {
  "$SLOT" run -w 1 -n wide "$@" 2> /dev/null
}

wide_seen_using() {
  local cores_milli="$1" learned
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 0.50
  wide -- bash -c 'i=0; while ((i < 50000)); do i=$((i + 1)); done'
  [ "$(last_admitted_weight)" -eq 1 ]
  learned="$(echo "$CI_SLOT_STATE_DIR"/observed/*)"
  [ -f "$learned" ]
  printf 'cores_milli=%s\nsamples=53\nstep=wide\n' "$cores_milli" > "$learned"
}

@test "a step that uses more than it declared is then admitted by what it really uses" {
  wide_seen_using 4000
  wide -- bash -c "touch $WORK/wide.started; until [ -f $WORK/release-a ]; do sleep 0.05; done" &
  wait_for "$WORK/wide.started"
  hold b 7
  queued b
  stays_absent "$WORK/b.started"
  run "$SLOT" status
  assert_contains "$output" "in use: 4"
  assert_contains "$output" "[observed, declared 1]"
  run "$SLOT" status -H
  assert_contains "$output" "4/1 "
  touch "$WORK/release-a"
  wait_for "$WORK/b.started"
}

@test "a step that uses more than the capacity is admitted with the capacity, never above" {
  wide_seen_using 14000
  wide -- true
  [ "$(last_admitted_weight)" -eq 10 ]
}

@test "a step run with --declared keeps its declared weight even when it uses more" {
  wide_seen_using 4000
  wide --declared -- true
  [ "$(last_admitted_weight)" -eq 1 ]
}

@test "a step declared 1 that keeps one core busy stays at 1" {
  wide_seen_using 1100
  wide -- true
  [ "$(last_admitted_weight)" -eq 1 ]
}

@test "runs ending on a saturated machine are not learned" {
  export CI_SLOT_OBSERVED_MIN_SECONDS=0
  machine_load 20.00
  busy; busy; busy
  machine_load 0.50
  hold_light
  wait_for "$WORK/light.started"
  hold b 6
  stays_absent "$WORK/b.started"
}

@test "a step past its timeout is killed with what it started, exits 124 naming it and gives its room back" {
  export CI_SLOT_KILL_GRACE_SECONDS=1
  hold a 2
  wait_for "$WORK/a.started"
  local started="$SECONDS"
  "$SLOT" run -w 8 -n hung-unit-tests -t 5 -- bash -c "sleep 60 & echo \$! > $WORK/grandchild; wait" 2> "$WORK/hung.err" &
  local hung=$!
  wait_for "$WORK/grandchild"
  hold b 8
  stays_absent "$WORK/b.started"
  local status=0
  wait "$hung" || status=$?
  [ "$status" -eq 124 ]
  [ "$((SECONDS - started))" -lt 30 ]
  grep -q "hung-unit-tests timed out after 5s" "$WORK/hung.err"
  ! kill -0 "$(cat "$WORK/grandchild")" 2> /dev/null
  wait_for "$WORK/b.started"
}

@test "the wait for room does not count in the timeout" {
  hold a 10
  wait_for "$WORK/a.started"
  "$SLOT" run -w 10 -t 2 -- bash -c "sleep 0.2; touch $WORK/b.done" 2> /dev/null &
  local waiting=$!
  sleep 3
  touch "$WORK/release-a"
  wait "$waiting"
  [ -e "$WORK/b.done" ]
}

@test "a fast step with a tight timeout passes, its input and output intact" {
  run bash -c "echo through | '$SLOT' run -w 1 -n lint --timeout 2m -- cat"
  [ "$status" -eq 0 ]
  [ "$output" = "through" ]
}

@test "every step gets the default timeout, overridden by CI_SLOT_TIMEOUT" {
  export CI_SLOT_KILL_GRACE_SECONDS=1
  export CI_SLOT_TIMEOUT=1
  run "$SLOT" run -w 1 -n no-flag -- sleep 30
  [ "$status" -eq 124 ]
}

@test "a run nested in another one keeps an explicit timeout" {
  export CI_SLOT_KILL_GRACE_SECONDS=1
  run "$SLOT" run -w 10 -t 0 -- "$SLOT" run -w 10 -n inner -t 1 -- sleep 30
  [ "$status" -eq 124 ]
  [[ "$output" == *"inner timed out"* ]]
}

@test "a timeout that is not a duration is a usage error" {
  run "$SLOT" run -t soon -- true
  [ "$status" -eq 2 ]
}

junit() {
  cat << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<testsuites>
  <testsuite name="login" tests="3">
    <testcase classname="Login" name="signs in"/>
    <testcase classname="Login" name="refuses a wrong password"><failure message="expected 401">got 200</failure></testcase>
    <testcase classname="Login" name="remembers the device"><skipped/></testcase>
  </testsuite>
</testsuites>
EOF
}

@test "a step gets an empty report directory of its own, removed once it ends" {
  "$SLOT" run -n first -- bash -c "ls -A \"\$CI_SLOT_REPORT_DIR\" > $WORK/listing; echo \"\$CI_SLOT_REPORT_DIR\" > $WORK/first"
  "$SLOT" run -n second -- bash -c "echo \"\$CI_SLOT_REPORT_DIR\" > $WORK/second"
  [ -n "$(cat "$WORK/first")" ]
  [ ! -s "$WORK/listing" ]
  [ "$(cat "$WORK/first")" != "$(cat "$WORK/second")" ]
  [ ! -e "$(cat "$WORK/first")" ]
}

@test "the tests, failures and failed tests of a JUnit report reach the history, the exit status untouched" {
  junit > "$WORK/report.xml"
  run "$SLOT" run -n unit -- bash -c "cp $WORK/report.xml \"\$CI_SLOT_REPORT_DIR/unit.xml\"; echo \"\$CI_SLOT_REPORT_DIR\" > $WORK/dir; exit 1"
  [ "$status" -eq 1 ]
  history_shows '"tests":3'
  history | grep -q '"status":1'
  history | grep -q '"failures":1'
  history | grep -q '"skipped":1'
  history | grep -q '"failed_tests":\["Login refuses a wrong password"\]'
  [ "$(history | wc -l)" -eq 1 ]
  wait_for_gone "$(cat "$WORK/dir")"
}

wait_for_gone() {
  local tries=0
  while [[ -e "$1" ]]; do
    tries=$((tries + 1))
    [[ "$tries" -lt 100 ]] || { echo "still there: $1"; return 1; }
    sleep 0.05
  done
}

@test "an unreadable report is ignored: same exit status, one history line without counts" {
  run "$SLOT" run -n broken -- bash -c "echo '<testsuite><testcase' > \"\$CI_SLOT_REPORT_DIR/broken.xml\"; echo \"\$CI_SLOT_REPORT_DIR\" > $WORK/dir"
  [ "$status" -eq 0 ]
  history_shows '"unreadable_reports":1'
  [ "$(history | wc -l)" -eq 1 ]
  ! history | grep -q '"tests"'
  wait_for_gone "$(cat "$WORK/dir")"
}

@test "the reports of a run nested in another one count for the outer step" {
  junit > "$WORK/report.xml"
  run "$SLOT" run -n outer -- "$SLOT" run -n inner -- bash -c "cp $WORK/report.xml \"\$CI_SLOT_REPORT_DIR/inner.xml\""
  [ "$status" -eq 0 ]
  history_shows '"tests":3'
  [ "$(history | wc -l)" -eq 1 ]
  history | grep -q '"name":"outer"'
}

@test "the history separates project, worktree and step, with the commit and whether the worktree had changes" {
  local project="$WORK/navette"
  git init -q "$project"
  git -C "$project" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
  git -C "$project" worktree add -q "$project/worktrees/sec-key" 2> /dev/null
  local commit
  commit="$(git -C "$project" rev-parse HEAD)"
  (cd "$project/worktrees/sec-key" && "$SLOT" run -n "navette/sec-key End to end" --inputs-hash abc123 -- true)
  touch "$project/worktrees/sec-key/new_spec.rb"
  (cd "$project/worktrees/sec-key" && "$SLOT" run -n "navette sec-key Server tests" -- true)
  [ -s "$CI_SLOT_STATE_DIR/history-$(date -u +%Y-%m).jsonl" ]
  history | head -n 1 | grep -q '"project":"navette","worktree":"sec-key","step":"End to end"'
  history | head -n 1 | grep -q "\"commit\":\"$commit\",\"dirty\":false,\"inputs_hash\":\"abc123\""
  history | tail -n 1 | grep -q '"step":"Server tests"'
  history | tail -n 1 | grep -q '"dirty":true'
  history | tail -n 1 | grep -q '"cpu_ms":[0-9]'
}

@test "help report gives the JUnit command of every supported tool" {
  run "$SLOT" help report
  [ "$status" -eq 0 ]
  for tool in rspec minitest Playwright vitest bats XCTest Gradle; do
    [[ "$output" == *"$tool"* ]]
  done
}

@test "a step released by TERM while it holds the room still records its reports" {
  junit > "$WORK/report.xml"
  local real_git
  real_git="$(command -v git)"
  stub git "[ \"\$1\" != --no-optional-locks ] || sleep 1; exec $real_git \"\$@\""
  set -m
  "$SLOT" run -n holder -- bash -c "cp $WORK/report.xml \"\$CI_SLOT_REPORT_DIR/ios unit (AVD).xml\"; touch $WORK/holder.started; while true; do sleep 0.05; done" 2> /dev/null &
  local holder=$!
  set +m
  wait_for "$WORK/holder.started"
  kill -TERM -- "-$holder"
  history_shows '"tests":3'
  history | grep -q '"status":143'
  [ "$(history | wc -l)" -eq 1 ]
}

@test "status -H tells a queue blocked by the load from one short of cores" {
  hold a 6
  wait_for "$WORK/a.started"
  hold b 2
  wait_for "$WORK/b.started"
  hold c 5
  queued c
  run "$SLOT" status -H
  [ "$status" -eq 0 ]
  assert_contains "$output" "Next: c needs 3 more free cores"
  assert_not_contains "$output" "Blocked by the load"
  CI_SLOT_MAX_LOAD=0.0001 run "$SLOT" status -H
  assert_contains "$output" "Blocked by the load"
}

@test "status -H estimates the time left from the past runs of the step" {
  mkdir -p "$CI_SLOT_STATE_DIR" "$WORK/project"
  cd "$WORK/project"
  printf '{"project":"project","step":"a","status":0,"wall_ms":600000}\n' > "$CI_SLOT_STATE_DIR/history-2026-01.jsonl"
  hold a 8
  wait_for "$WORK/a.started"
  hold b 5
  queued b
  ln -sf "$(PATH="$ORIGINAL_PATH" command -v jq)" "$STUB_DIR/jq"
  run "$SLOT" status -H
  [[ "$output" =~ in\ ~(9m[0-9]+s|10m00s):\ when\ a\ ends ]]
}

@test "status -H --rows groups the neighbours of one worktree and fits the height" {
  local name
  hold a 10
  wait_for "$WORK/a.started"
  for name in b c d; do
    hold "$name" 2
    queued "$name"
  done
  run "$SLOT" status -H --rows 14
  [ "${#lines[@]}" -le 14 ]
  assert_contains "$output" "3 steps"
}
