#!/usr/bin/env bats
#
# author-media.sh of pre-manual-review-pr against a stubbed gh and curl:
# the gh token sent with each download must reach github.com only.
#

load helpers

SCRIPT="$REPO_ROOT/agents/skills/pre-manual-review-pr/scripts/author-media.sh"

setup() {
  setup_sandbox
  export PATH="$PATH:$(dirname "$(command -v jq)")"
  export MEDIA_DIR="$BATS_TEST_TMPDIR/media"
  export PR_JSON="$BATS_TEST_TMPDIR/pr.json"
  stub gh "case \"\$*\" in
  'auth token') echo secret-token ;;
  'api graphql'*) jq '{data: {repository: {pullRequest: .}}}' '$PR_JSON' | jq \"\${@: -1}\" ;;
  *pulls/12/files*) echo app/views/home.html.erb ;;
  *pulls/12*) echo head-sha ;;
  *contents/*) echo blob ;;
esac"
  stub curl "printf '%s\\n' \"\$(cat)\" >> '$STUB_DIR/curl.stdin'
output=''; url=''
while [[ \$# -gt 0 ]]; do
  case \"\$1\" in -o) output=\"\$2\"; shift ;; https://*) url=\"\$1\" ;; esac
  shift
done
case \"\$url\" in
  *dead*) printf '<html>Not Found</html>' > \"\$output\" ;;
  *) echo iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg== | base64 -d > \"\$output\" ;;
esac"
}

pull_request_with_body() {
  jq -n --arg body "$1" '{
    url: "https://github.com/acme/app/pull/12", createdAt: "2026-12-01T10:00:00Z", body: $body,
    author: {__typename: "User", login: "alice"}, userContentEdits: {nodes: []},
    comments: {nodes: []}, reviews: {nodes: []},
    timelineItems: {nodes: [{__typename: "PullRequestCommit", commit: {oid: "head-sha", committedDate: "2026-12-01T09:00:00Z"}}]}
  }' > "$PR_JSON"
}

@test "the token goes to github.com attachments only, through stdin" {
  pull_request_with_body '![Le panier](https://github.com/user-attachments/assets/1234-abcd)
![Ailleurs](https://github.com.evil.example/user-attachments/assets/5678)
<img alt="tiers" src="https://evil.example/user-attachments/assets/9999">'

  run "$SCRIPT" https://github.com/acme/app/pull/12 "$MEDIA_DIR"

  assert_equal "$status" 0
  assert_equal "$(stub_calls curl | grep -c https://)" 1
  assert_contains "$(stub_calls curl)" "https://github.com/user-attachments/assets/1234-abcd"
  assert_not_contains "$(stub_calls curl)" "secret-token"
  assert_not_contains "$(stub_calls curl)" "--location-trusted"
  assert_equal "$(cat "$STUB_DIR/curl.stdin")" "Authorization: token secret-token"
  assert_equal "$(jq -r '.[0].alt + " " + .[0].status' <<< "$output")" "Le panier ok"
}

@test "a media GitHub refuses to serve is reported unreadable, not dropped" {
  pull_request_with_body '![Écran](https://github.com/user-attachments/assets/dead-0001)'

  run "$SCRIPT" acme/app#12 "$MEDIA_DIR"

  assert_equal "$status" 0
  assert_equal "$(jq -r '.[0].status' <<< "$output")" "unreadable"
  assert_equal "$(jq -r '.[0].file' <<< "$output")" ""
}
