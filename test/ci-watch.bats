#!/usr/bin/env bats
#
# ci-watch (ags precheck) and ci-dispatch (its hand-off) against a
# stubbed gh and navette and fake-herdr, with the real herdr-dispatch
# in between.
#

bats_require_minimum_version 1.5.0

load helpers

setup() {
  setup_sandbox
  export PATH="$PATH:$(dirname "$(command -v jq)")"
  export AGS_JOB_STATE_DIR="$BATS_TEST_TMPDIR/job-state"
  export AGS_STAGED_STATE_DIR="$BATS_TEST_TMPDIR/staged"
  export CI_WATCH_HISTORY_DIR="$BATS_TEST_TMPDIR/history"
  export FAKE_HERDR_WORLD="$BATS_TEST_TMPDIR/world"
  export HERDR_DISPATCH_STATE_DIR="$BATS_TEST_TMPDIR/dispatch-state"
  mkdir -p "$AGS_JOB_STATE_DIR" "$AGS_STAGED_STATE_DIR" "$FAKE_HERDR_WORLD/agents" "$FAKE_HERDR_WORLD/workspaces"
  cp "$REPO_ROOT/test/fixtures/herdr-dispatch/fake-herdr" "$STUB_DIR/herdr"
  chmod +x "$STUB_DIR/herdr"
  cp "$REPO_ROOT/test/fixtures/herdr-dispatch/fake-claude" "$STUB_DIR/claude"
  chmod +x "$STUB_DIR/claude"
  printf '1\tHome\t%s' "$HOME" > "$FAKE_HERDR_WORLD/workspaces/w1"
  echo '[]' > "$BATS_TEST_TMPDIR/events"
  echo '[]' > "$BATS_TEST_TMPDIR/repos"
  echo '[]' > "$BATS_TEST_TMPDIR/pulls"
  : > "$BATS_TEST_TMPDIR/gone"
  stub gh "case \"\$*\" in
  run\ rerun*) [[ ! -f '$BATS_TEST_TMPDIR/rerun-refused' ]] ;;
  *events*) if [[ -f '$BATS_TEST_TMPDIR/rate-limited' ]]; then echo 'gh: API rate limit exceeded for user ID 1. (HTTP 403)' >&2; exit 1; fi
    cat '$BATS_TEST_TMPDIR/events' ;;
  *author:@me*) jq '{data: {viewer: {login: \"me\"}, search: {nodes: .}}}' '$BATS_TEST_TMPDIR/pulls' ;;
  *) jq --rawfile gone '$BATS_TEST_TMPDIR/gone' '(\$gone | split(\"\\n\")) as \$gone | {data: (to_entries | map({key: \"r\\(.key)\", value: (if (.value.nameWithOwner | IN(\$gone[])) then null else .value end)}) | from_entries)}' '$BATS_TEST_TMPDIR/repos'
    if [[ -s '$BATS_TEST_TMPDIR/gone' ]]; then echo \"gh: Could not resolve to a Repository with the name '\$(cat '$BATS_TEST_TMPDIR/gone')'.\" >&2; exit 1; fi ;;
esac"
  stub navette
  touch "$AGS_JOB_STATE_DIR/ignored"
  mkdir -p "$HOME/work"
}

teardown() {
  pkill -f "$BATS_TEST_TMPDIR/" 2> /dev/null || true
}

commit_with() {
  local sha="$1" check="$2" conclusion="$3" run="$4"
  jq -n --arg sha "$sha" --arg check "$check" --arg conclusion "$conclusion" --argjson run "$run" \
    '{oid: $sha, committedDate: "2026-12-04T10:00:00Z",
      statusCheckRollup: {contexts: {nodes: [{name: $check, status: "COMPLETED", conclusion: $conclusion,
        checkSuite: {app: {slug: "github-actions"}, workflowRun: {databaseId: $run}}}]}}}'
}

default_branch() {
  local repository="$1" sha="$2" conclusion="${3:-FAILURE}" run="${4:-100}"
  jq --arg repository "$repository" --argjson commit "$(commit_with "$sha" test "$conclusion" "$run")" \
    '[.[] | select(.nameWithOwner != $repository)]
     + [{nameWithOwner: $repository, isArchived: false, defaultBranchRef: {name: "main", target: $commit}}]' \
    "$BATS_TEST_TMPDIR/repos" > "$BATS_TEST_TMPDIR/repos.new"
  mv "$BATS_TEST_TMPDIR/repos.new" "$BATS_TEST_TMPDIR/repos"
  jq --arg repository "$repository" '. + [{type: "PushEvent", repo: {name: $repository}}]' \
    "$BATS_TEST_TMPDIR/events" > "$BATS_TEST_TMPDIR/events.new"
  mv "$BATS_TEST_TMPDIR/events.new" "$BATS_TEST_TMPDIR/events"
}

pull_request() {
  local url="$1" branch="$2" sha="$3" author="${4:-me}" run="${5:-200}"
  jq --arg url "$url" --arg branch "$branch" --arg author "$author" --argjson commit "$(commit_with "$sha" test FAILURE "$run")" \
    '. + [{url: $url, isDraft: false, headRefName: $branch, author: {login: $author},
           repository: {nameWithOwner: ($url | split("/")[3:5] | join("/"))},
           commits: {nodes: [{commit: $commit}]}}]' \
    "$BATS_TEST_TMPDIR/pulls" > "$BATS_TEST_TMPDIR/pulls.new"
  mv "$BATS_TEST_TMPDIR/pulls.new" "$BATS_TEST_TMPDIR/pulls"
}

precheck() {
  rm -rf "$AGS_STAGED_STATE_DIR" && mkdir -p "$AGS_STAGED_STATE_DIR"
  "$REPO_ROOT/bin/ci-watch"
}

promote() {
  local entry
  for entry in "$AGS_STAGED_STATE_DIR"/*; do
    [[ -e "$entry" ]] || continue
    mv "$entry" "$AGS_JOB_STATE_DIR/"
  done
}

run_job() {
  local output status=0
  output="$(precheck)" || status=$?
  if [[ "$status" -eq 1 ]]; then
    promote
    return 1
  fi
  [[ "$status" -eq 0 ]] || return "$status"
  printf 'Preprompt: never ask questions.\n\n%s\n' "$output" | "$REPO_ROOT/bin/ci-dispatch" > /dev/null || return 9
  promote
}

tabs_created() {
  cat "$FAKE_HERDR_WORLD/tabs" 2> /dev/null || true
}

reruns() {
  stub_calls gh | grep '^run rerun' || true
}

wait_for_tabs() {
  local deadline=$((SECONDS + 20))
  while [[ $SECONDS -lt $deadline ]]; do
    [[ "$(tabs_created | grep -c .)" -ge "$1" ]] && return 0
    sleep 0.3
  done
  echo "timed out waiting for $1 tabs: $(tabs_created)"
  return 1
}

prompt_of() {
  local deadline=$((SECONDS + 20))
  while [[ $SECONDS -lt $deadline && ! -s "$FAKE_HERDR_WORLD/agents/$1/prompts" ]]; do
    sleep 0.3
  done
  cat "$FAKE_HERDR_WORLD/agents/$1/prompts" 2> /dev/null || true
}

jobs_settled() {
  local deadline=$((SECONDS + 30))
  while [[ $SECONDS -lt $deadline ]]; do
    "$REPO_ROOT/bin/herdr-dispatch" status | cut -f4 | grep -qE 'queued|sending' || return 0
    sleep 0.3
  done
  echo "jobs still running: $("$REPO_ROOT/bin/herdr-dispatch" status)"
  return 1
}

inbox_posts() {
  stub_calls navette | grep -c '^post ' || true
}

@test "a new red on a default branch is re-run once, then opens one ci-fix tab, and is not listed again" {
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  assert_equal "$(reruns)" "run rerun 4242 --failed -R acme/app"
  assert_equal "$(tabs_created)" ""
  run_job
  wait_for_tabs 1
  assert_equal "$(tabs_created | cut -f2)" "ci-app-main"
  assert_contains "$(prompt_of ci-app-main)" "Load the ci-fix skill"
  assert_contains "$(prompt_of ci-app-main)" "https://github.com/acme/app/actions/runs/4242"
  run precheck
  assert_equal "$status" 1
  assert_equal "$(reruns | grep -c .)" "1"
}

@test "a red that turns green after its re-run goes to the flaky registry, not to a tab" {
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  default_branch acme/app abc1234 SUCCESS 4242
  run run_job
  assert_equal "$status" 1
  assert_equal "$(tabs_created)" ""
  assert_equal "$(cut -f1-3 "$CI_WATCH_HISTORY_DIR/flaky.tsv")" "acme/app	abc1234	test"
}

@test "the first run records the existing reds without listing anything" {
  rm "$AGS_JOB_STATE_DIR/ignored"
  default_branch acme/app abc1234
  pull_request https://github.com/acme/app/pull/7 feature/x def5678
  run run_job
  assert_equal "$status" 1
  assert_equal "$(reruns)" ""
  run precheck
  assert_equal "$status" 1
  assert_equal "$(tabs_created)" ""
}

@test "a red pull request whose branch a Claude works on in a worktree wakes its item instead of opening a tab" {
  mkdir -p "$HOME/work/app"
  git -C "$HOME/work/app" init -q -b main
  git -C "$HOME/work/app" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  git -C "$HOME/work/app" remote add origin git@github.com:acme/app.git
  git -C "$HOME/work/app" worktree add -q -b feature/x "$HOME/work/app-worktrees/fix-x"
  mkdir -p "$FAKE_HERDR_WORLD/agents/w1:p7"
  echo w1 > "$FAKE_HERDR_WORLD/agents/w1:p7/workspace_id"
  echo working > "$FAKE_HERDR_WORLD/agents/w1:p7/status"
  echo "$HOME/work/app-worktrees/fix-x" > "$FAKE_HERDR_WORLD/agents/w1:p7/cwd"
  pull_request https://github.com/acme/app/pull/7 feature/x def5678
  run_job
  run_job
  assert_equal "$(tabs_created)" ""
  assert_contains "$(stub_calls navette)" "post --key worktree:app:fix-x --status waiting"
  run precheck
  assert_equal "$status" 1
}

@test "four reds at once open three tabs, then the fourth at the next run" {
  local repository
  for repository in acme/one acme/two acme/three acme/four; do
    default_branch "$repository" abc1234
  done
  run_job
  run_job
  wait_for_tabs 3
  assert_equal "$(tabs_created | grep -c .)" "3"
  run_job
  wait_for_tabs 4
  assert_equal "$(tabs_created | cut -f2 | sort | tr '\n' ' ')" "ci-four-main ci-one-main ci-three-main ci-two-main "
}

@test "a red pull request of someone else is ignored" {
  pull_request https://github.com/acme/app/pull/9 feature/theirs def5678 alice
  run run_job
  assert_equal "$status" 1
  run run_job
  assert_equal "$status" 1
  assert_equal "$(reruns)" ""
  assert_equal "$(tabs_created)" ""
}

@test "a re-run GitHub refuses does not loop: the red goes to a ci-fix tab at the next run" {
  touch "$BATS_TEST_TMPDIR/rerun-refused"
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  run_job
  wait_for_tabs 1
  assert_equal "$(tabs_created | cut -f2)" "ci-app-main"
}

@test "an exhausted GitHub rate limit skips the run instead of failing the job" {
  touch "$BATS_TEST_TMPDIR/rate-limited"
  run precheck
  assert_equal "$status" 75
}

@test "a red repository is still listed when another one no longer exists on GitHub" {
  default_branch acme/app abc1234
  default_branch acme/gone def5678
  echo acme/gone > "$BATS_TEST_TMPDIR/gone"
  run --separate-stderr precheck
  assert_equal "$status" 0
  assert_equal "$(cut -f1,2 <<< "$output")" "rerun	acme/app"
}

@test "a repository that no longer exists is named when nothing else is red" {
  default_branch acme/app abc1234 SUCCESS
  default_branch acme/gone def5678
  echo acme/gone > "$BATS_TEST_TMPDIR/gone"
  run --separate-stderr precheck
  assert_equal "$status" 1
  assert_contains "$output" "unreadable: acme/gone"
}

@test "GitHub out of reach skips the run instead of failing the job" {
  stub gh "printf 'error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com\n' >&2; exit 1"
  run precheck
  assert_equal "$status" 75
}

@test "a red whose ci-fix tab fails three times is told to the inbox once, then no longer listed" {
  touch "$FAKE_HERDR_WORLD/tab_create_error"
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  local n
  for n in 1 2 3; do
    run_job
    jobs_settled
  done
  assert_equal "$("$REPO_ROOT/bin/herdr-dispatch" status | cut -f4 | grep -c failed)" "3"
  assert_equal "$(inbox_posts)" "0"
  run_job
  assert_equal "$(inbox_posts)" "1"
  assert_contains "$(stub_calls navette)" "CI rouge à reprendre à la main : acme/app (main)"
  assert_contains "$(stub_calls navette)" "https://github.com/acme/app/actions/runs/4242"
  rm "$FAKE_HERDR_WORLD/tab_create_error"
  run run_job
  assert_equal "$status" 1
  assert_equal "$(tabs_created)" ""
}

@test "a red whose ci-fix tab failed once gets another one, then is not listed again" {
  touch "$FAKE_HERDR_WORLD/tab_create_error"
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  run_job
  jobs_settled
  rm "$FAKE_HERDR_WORLD/tab_create_error"
  run_job
  jobs_settled
  assert_equal "$(tabs_created | cut -f2)" "ci-app-main"
  run run_job
  assert_equal "$status" 1
  assert_equal "$(reruns | grep -c .)" "1"
  assert_equal "$(inbox_posts)" "0"
}

@test "a red whose send left no trace is told to the inbox rather than sent twice" {
  default_branch acme/app abc1234 FAILURE 4242
  run_job
  echo "fix|acme/app|abc1234|test" >> "$AGS_JOB_STATE_DIR/dispatched"
  "$REPO_ROOT/bin/dispatch-outcomes" record 20200101000000-000000000001-0123abcd "fix|acme/app|abc1234|test"
  run_job
  assert_equal "$(inbox_posts)" "1"
  assert_equal "$(tabs_created)" ""
  run run_job
  assert_equal "$status" 1
}
