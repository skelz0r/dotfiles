#!/usr/bin/env bats
#
# blocked-calls (ags precheck without agent) against a stubbed curl that
# answers as Sentry and a fake navette that keeps its items in a file.
#

bats_require_minimum_version 1.5.0

load helpers

setup() {
  local ruby
  ruby="$(ruby -e 'print RbConfig.ruby')"
  setup_sandbox
  export PATH="$PATH:$(dirname "$(command -v jq)")"
  ln -s "$ruby" "$STUB_DIR/ruby"
  export TZ=UTC
  export AGS_JOB_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export AGS_PRECHECK_WARNINGS="$BATS_TEST_TMPDIR/warnings"
  export FAKE_NAVETTE_ITEMS="$BATS_TEST_TMPDIR/items.json"
  export SENTRY="$BATS_TEST_TMPDIR/sentry"
  export VOLUMES="$BATS_TEST_TMPDIR/volumes"
  export BLOCKED_CALLS_NOW="2026-12-30T20:00:00Z"
  mkdir -p "$AGS_JOB_STATE_DIR" "$SENTRY" "$VOLUMES"
  echo fake > "$BATS_TEST_TMPDIR/token"
  echo '[]' > "$SENTRY/issues"
  cp "$REPO_ROOT/test/fixtures/blocked-calls/fake-navette" "$STUB_DIR/navette"
  stub curl 'url="${@: -1}"
case "$url" in
  telnet:*) printf "AS | IP | BGP Prefix | CC | Registry | Allocated | AS Name\n64500 | 192.0.2.1 | 192.0.2.0/24 | FR | ripencc | 2020-01-01 | EXAMPLE - Example Hosting, FR\n"; exit 0 ;;
esac
[[ -f "$SENTRY/unreachable" ]] && exit 28
printf "HTTP/1.1 %s X\r\nContent-Type: application/json\r\n\r\n" "$(cat "$SENTRY/status" 2> /dev/null || echo 200)"
case "$url" in
  */events/*) id="${url#*/issues/}"; cat "$SENTRY/events-${id%%/*}" ;;
  *) cat "$SENTRY/issues" ;;
esac'
}

blocked() {
  local id="$1" caller="$2" ip="$3" at="$4" reason="${5:-ip_not_allowed}" text="IP not in the allowed list"
  [[ "$reason" == country_not_allowed ]] && text="IP located abroad"
  [[ "$reason" == authorization_request_suspended ]] && text="habilitation suspended"
  [[ -f "$SENTRY/events-$id" ]] || echo '[]' > "$SENTRY/events-$id"
  jq --arg ip "$ip" --arg at "$at" --arg reason "$reason" \
    '[{eventID: "\($at)-\($ip)", dateCreated: $at, contexts: {"Blocked call": {reason: $reason, ip: $ip, ip_country: "FR",
      editor_name: "Editor [x](http://evil.test) `id`", editor_siret: "00000000000000",
      endpoint: "api_particulier/v3/example#show"}}}] + .' "$SENTRY/events-$id" > "$SENTRY/new"
  mv "$SENTRY/new" "$SENTRY/events-$id"
  jq --arg id "$id" --arg title "Call blocked, $text: $caller" --arg at "$at" --argjson count "$(jq length "$SENTRY/events-$id")" \
    '(map(select(.id == $id).firstSeen) | first // $at) as $first
     | [{id: $id, title: $title, count: "\($count)", firstSeen: $first, lastSeen: $at,
         permalink: "https://errors.data.gouv.fr/organizations/sentry/issues/\($id)/"}] + map(select(.id != $id))' \
    "$SENTRY/issues" > "$SENTRY/new"
  mv "$SENTRY/new" "$SENTRY/issues"
}

watch_calls() {
  run --separate-stderr "$REPO_ROOT/bin/blocked-calls" --token-file "$BATS_TEST_TMPDIR/token" \
    --volumes-dir "$VOLUMES" --target "$HOME" "$@"
}

item() {
  jq -r --arg key "blocked-call:apistration:$1" ".[\$key] | $2" "$FAKE_NAVETTE_ITEMS"
}

item_count() {
  jq length "$FAKE_NAVETTE_ITEMS" 2> /dev/null || echo 0
}

set_item() {
  jq --arg key "blocked-call:apistration:$1" ".[\$key] |= ($2)" "$FAKE_NAVETTE_ITEMS" > "$FAKE_NAVETTE_ITEMS.new"
  mv "$FAKE_NAVETTE_ITEMS.new" "$FAKE_NAVETTE_ITEMS"
}

@test "a first blocked IP opens an item waiting for the user" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$status" 1
  assert_equal "$output" "items : 1 créés"
  assert_equal "$(item datapass-11111 .status)" waiting
  assert_contains "$(item datapass-11111 .description)" "192.0.2.1"
  assert_contains "$(item datapass-11111 .description)" "Example Hosting"
  assert_contains "$(item datapass-11111 .description)" "Appel isolé"
  assert_contains "$(item datapass-11111 '.links[0]')" "https://particulier.api.gouv.fr/admin/habilitations?q%5Bexternal_id_eq%5D=11111"
}

@test "an IP masked by Sentry still counts, without a warning" {
  blocked 1 "DataPass 11111" "[ip]" 2026-12-30T17:00:00Z
  watch_calls
  assert_equal "$output" "items : 1 créés"
  assert_contains "$(item datapass-11111 .description)" "masquée par Sentry"
  assert_contains "$(item datapass-11111 .description)" "logs d'accès"
  assert_contains "$(item datapass-11111 .description)" "Appel isolé"
  blocked 1 "DataPass 11111" "[ip]" 2026-12-30T18:00:00Z
  blocked 1 "DataPass 11111" "[ip]" 2026-12-30T19:00:00Z
  watch_calls
  assert_contains "$(item datapass-11111 .description)" "a sans doute changé d'IP"
  assert_equal "$(cat "$AGS_PRECHECK_WARNINGS" 2> /dev/null)" ""
}

@test "masked IPs are no common cause of a burst" {
  for n in $(seq 1 13); do blocked "$n" "DataPass 100$n" "[ip]" 2026-12-30T19:00:00Z; done
  watch_calls
  assert_contains "$(item burst .title)" "13 habilitations d'un coup"
  assert_not_contains "$(item burst .description)" "[ip]"
}

@test "an IP neither readable nor masked is warned about" {
  blocked 1 "DataPass 11111" "not an IP" 2026-12-30T19:00:00Z
  watch_calls
  assert_contains "$(cat "$AGS_PRECHECK_WARNINGS")" "sans IP lisible"
}

@test "an item carries neither SIRET nor markup from Sentry" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_not_contains "$(item datapass-11111 .description)" 00000000000000
  assert_not_contains "$(item datapass-11111 .description)" "http://"
}

@test "two blocked habilitations open two items" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  blocked 2 "DataPass 22222" 192.0.2.2 2026-12-30T19:01:00Z
  watch_calls
  assert_equal "$(item_count)" 2
}

@test "an habilitation blocked for two reasons keeps one item" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  blocked 2 "DataPass 11111" 192.0.2.2 2026-12-30T19:01:00Z country_not_allowed
  watch_calls
  assert_equal "$(item_count)" 1
  assert_contains "$(item datapass-11111 .description)" "IP absente de la liste autorisée"
  assert_contains "$(item datapass-11111 .description)" "IP située à l'étranger"
}

@test "without habilitation, the item is the editor's" {
  blocked 1 "editor Éditeur Test, no habilitation resolved" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$(item editeur-test .status 2> /dev/null)" null
  assert_equal "$(item editor-editeur-test .status)" waiting
}

@test "a run without news posts nothing" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  watch_calls
  assert_equal "$output" "aucun nouveau blocage"
  assert_equal "$(item datapass-11111 .posts)" 1
}

@test "repeated refusals say the client probably changed IP, in the same item" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T17:00:00Z
  watch_calls
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T18:00:00Z
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$(item_count)" 1
  assert_contains "$(item datapass-11111 .description)" "a sans doute changé d'IP"
}

@test "a suspended habilitation that calls is told apart" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z authorization_request_suspended
  watch_calls
  assert_contains "$(item datapass-11111 .title)" "suspendue"
  assert_contains "$(item datapass-11111 '.options | join(",")')" "réactive"
}

@test "an archived item stays archived while the same IP goes on" {
  for hour in 14 15 16; do blocked 1 "DataPass 11111" 192.0.2.1 "2026-12-30T$hour:00:00Z"; done
  watch_calls
  set_item datapass-11111 '.status = "done"'
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$output" "aucun nouveau blocage"
  assert_equal "$(item datapass-11111 .status)" done
}

@test "an archived item comes back for another IP" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T18:00:00Z
  watch_calls
  set_item datapass-11111 '.status = "done"'
  blocked 1 "DataPass 11111" 192.0.2.9 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$output" "items : 1 rouverts"
  assert_equal "$(item datapass-11111 .status)" waiting
}

@test "an item archived as isolated comes back once the refusals repeat" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T16:00:00Z
  watch_calls
  set_item datapass-11111 '.status = "done"'
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T17:00:00Z
  watch_calls
  assert_equal "$(item datapass-11111 .status)" done
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T18:00:00Z
  watch_calls
  assert_equal "$(item datapass-11111 .status)" waiting
}

@test "an archived item comes back when the refusals resume after a quiet period" {
  for hour in 14 15 16; do blocked 1 "DataPass 11111" 192.0.2.1 "2026-12-30T$hour:00:00Z"; done
  watch_calls
  set_item datapass-11111 '.status = "done"'
  export BLOCKED_CALLS_NOW=2027-01-08T20:00:00Z
  blocked 1 "DataPass 11111" 192.0.2.1 2027-01-08T19:00:00Z
  watch_calls
  assert_equal "$(item datapass-11111 .status)" waiting
}

@test "an item a session works on or rewrote is left alone, its news kept for later" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T18:00:00Z
  watch_calls
  set_item datapass-11111 '.description = "Script prêt"'
  blocked 1 "DataPass 11111" 192.0.2.9 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$(item datapass-11111 .description)" "Script prêt"
  set_item datapass-11111 '.status = "info"'
  watch_calls
  assert_equal "$(item datapass-11111 .posts)" 1
  set_item datapass-11111 '.status = "done"'
  watch_calls
  assert_equal "$(item datapass-11111 .status)" waiting
  assert_contains "$(item datapass-11111 .description)" "192.0.2.9"
}

@test "only a big client rings the chat" {
  printf 'habilitation;api;groupe;editeur;ip;reseau;pays;autres;appels depuis juillet\n11111;p;g;e;192.0.2.7;n;FR;0;250000\n22222;p;g;e;192.0.2.8;n;FR;0;12\n' \
    > "$VOLUMES/habilitations-sans-editeur-4-ip-max.csv"
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  blocked 2 "DataPass 22222" 192.0.2.2 2026-12-30T19:01:00Z
  watch_calls
  assert_equal "$(item datapass-11111 .notified)" 1
  assert_equal "$(item datapass-22222 .notified)" 0
}

@test "a burst opens ten items a run and says so once" {
  for n in $(seq 1 13); do blocked "$n" "DataPass 100$n" 192.0.2.1 2026-12-30T19:00:00Z; done
  watch_calls
  assert_equal "$(item_count)" 11
  assert_contains "$(item burst .title)" "13 habilitations d'un coup"
  assert_contains "$(item burst .description)" '`192.0.2.1` : 3 habilitations'
  watch_calls
  assert_equal "$(item_count)" 14
  assert_equal "$(item burst .notified)" 1
  assert_contains "$(item burst .title)" "tous les items sont créés"
  watch_calls
  assert_equal "$output" "aucun nouveau blocage"
}

@test "a Sentry outage posts nothing and does not pass for calm" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  touch "$SENTRY/unreachable"
  watch_calls
  assert_equal "$status" 75
  assert_contains "$output" "Sentry injoignable"
  assert_equal "$(item_count)" 0
  rm "$SENTRY/unreachable"
  echo 502 > "$SENTRY/status"
  watch_calls
  assert_equal "$status" 75
  echo 401 > "$SENTRY/status"
  watch_calls
  assert_not_contains "$status" 75
  assert_contains "$stderr" "refuse le jeton"
}

@test "navette answering after a retry is no error, its notice kept in the log" {
  export AGS_PRECHECK_LOG="$BATS_TEST_TMPDIR/log"
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T18:00:00Z
  watch_calls
  blocked 1 "DataPass 11111" 192.0.2.2 2026-12-30T19:00:00Z
  touch "$FAKE_NAVETTE_ITEMS.restarting"
  watch_calls
  assert_equal "$status" 1
  assert_equal "$output" "items : 1 mis à jour"
  assert_equal "$stderr" ""
  assert_contains "$(cat "$AGS_PRECHECK_LOG")" "nouvel essai"
}

@test "a refused post is an error, retried at the next run" {
  blocked 1 "DataPass 11111" 192.0.2.1 2026-12-30T19:00:00Z
  touch "$FAKE_NAVETTE_ITEMS.down"
  watch_calls
  assert_equal "$status" 2
  rm "$FAKE_NAVETTE_ITEMS.down"
  watch_calls
  assert_equal "$output" "items : 1 créés"
}

@test "a title the job cannot read is warned about" {
  blocked 1 "something else entirely" 192.0.2.1 2026-12-30T19:00:00Z
  watch_calls
  assert_equal "$(item_count)" 0
  assert_contains "$(cat "$AGS_PRECHECK_WARNINGS")" "titre inconnu"
}
