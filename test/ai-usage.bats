#!/usr/bin/env bats
#
# ai-usage reads each Claude account's token from its own keychain entry
# and calls a usage API that answers 429 when called too often: a wrong
# entry shows another account's usage, a missing throttle locks the
# account out, a leaked token exposes the subscription.
#

load helpers

TOKEN="sk-ant-oat01-SECRET-TOKEN"
USAGE_BODY='{"five_hour":{"utilization":42.0,"resets_at":"2099-01-01T10:00:00.000000+00:00"},"seven_day":{"utilization":7.0,"resets_at":"2099-01-05T10:00:00.000000+00:00"}}'

setup() {
  setup_sandbox
  export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
  export SECURITY_EXPIRES_AT=4102444800000
  stub security 'printf "{\"claudeAiOauth\":{\"accessToken\":\"'"$TOKEN"'\",\"expiresAt\":%s}}\n" "$SECURITY_EXPIRES_AT"'
  stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == "-o" ]] && out="$2"; shift; done; cat > /dev/null; printf "%s" "$CURL_BODY" > "$out"; printf "%s" "${CURL_CODE:-200}"'
  stub codexbar 'exit 1'
  stub agy 'exit 1'
  export CURL_BODY="$USAGE_BODY"
  export CACHE="$HOME/.cache/ai-usage"
  AI_USAGE="$REPO_ROOT/bin/ai-usage"
}

age_attempts() {
  local stamp
  for stamp in "$CACHE"/*.attempt; do
    echo "$(( $(date +%s) - 301 ))" > "$stamp"
  done
}

curl_count() {
  stub_calls curl | grep -c . || true
}

@test "the personal account reads the default keychain entry, Superdocu the one hashed from its folder" {
  local hash
  hash="$(printf '%s' "$HOME/.claude-superdocu" | shasum -a 256 | cut -c1-8)"
  "$AI_USAGE" refresh
  assert_contains "$(stub_calls security)" "-s Claude Code-credentials -w"
  assert_contains "$(stub_calls security)" "-s Claude Code-credentials-$hash -w"
  assert_equal "$(curl_count)" "2"
}

@test "each account is called at most once every 5 minutes" {
  "$AI_USAGE" refresh
  "$AI_USAGE" refresh
  assert_equal "$(curl_count)" "2"
  age_attempts
  "$AI_USAGE" refresh
  assert_equal "$(curl_count)" "4"
}

@test "a 429 keeps showing the last valid usage with its age and the error" {
  "$AI_USAGE" refresh
  age_attempts
  CURL_CODE=429 CURL_BODY='{"error":"rate_limited"}' "$AI_USAGE" refresh
  run "$AI_USAGE" show
  assert_contains "$output" "Claude perso"
  assert_contains "$output" "42 %"
  assert_contains "$output" "API limitée (429)"
}

@test "an expired token is not sent and the cached usage stays shown" {
  "$AI_USAGE" refresh
  age_attempts
  SECURITY_EXPIRES_AT=1000 "$AI_USAGE" refresh
  assert_equal "$(curl_count)" "2"
  run "$AI_USAGE" show
  assert_contains "$output" "42 %"
  assert_contains "$output" "jeton expiré"
}

@test "the token never reaches curl's arguments, the output nor the cache" {
  "$AI_USAGE" refresh
  run "$AI_USAGE" show
  assert_not_contains "$(stub_calls curl)" "$TOKEN"
  assert_not_contains "$output" "$TOKEN"
  run grep -r "$TOKEN" "$CACHE"
  assert_equal "$status" "1"
}

@test "a refresh run by the macOS system bash, as launchd does, still writes the cache" {
  [[ -x /bin/bash ]] || skip "no /bin/bash"
  /bin/bash "$AI_USAGE" refresh
  run "$AI_USAGE" show
  assert_contains "$output" "42 %"
  assert_equal "$(find "$CACHE" -name '.*' -type f | wc -l | tr -d ' ')" "0"
}
