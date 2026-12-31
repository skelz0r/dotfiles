#!/usr/bin/env bats
#
# unfiltered-calls (ags precheck without agent) against a stubbed
# outis-sql that answers from a list of calls, stubbed network databases
# and a fake navette that keeps its items in a file.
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
  export PRODUCTION="$BATS_TEST_TMPDIR/production"
  mkdir -p "$AGS_JOB_STATE_DIR" "$PRODUCTION"
  touch "$AGS_JOB_STATE_DIR/dbip-asn.mmdb" "$AGS_JOB_STATE_DIR/geolite2-country.mmdb" "$PRODUCTION/calls"
  echo "11111 entreprise" > "$PRODUCTION/population"
  cp "$REPO_ROOT/test/fixtures/blocked-calls/fake-navette" "$STUB_DIR/navette"
  cp "$REPO_ROOT/test/fixtures/unfiltered-calls/fake-outis-sql" "$STUB_DIR/outis-sql"
  cp "$REPO_ROOT/test/fixtures/unfiltered-calls/fake-mmdblookup" "$STUB_DIR/mmdblookup"
  stub curl 'exit 22'
}

call() {
  echo "$1 $2 $3 ${4:-1}" >> "$PRODUCTION/calls"
}

watch_at() {
  export UNFILTERED_CALLS_NOW="$1"
  run --separate-stderr "$REPO_ROOT/bin/unfiltered-calls" --target "$HOME"
}

item() {
  jq -r --arg key "unfiltered-call:apistration:datapass-$1" ".[\$key] | $2" "$FAKE_NAVETTE_ITEMS"
}

item_count() {
  jq length "$FAKE_NAVETTE_ITEMS" 2> /dev/null || echo 0
}

set_item() {
  jq --arg key "unfiltered-call:apistration:datapass-$1" ".[\$key] |= ($2)" "$FAKE_NAVETTE_ITEMS" > "$FAKE_NAVETTE_ITEMS.new"
  mv "$FAKE_NAVETTE_ITEMS.new" "$FAKE_NAVETTE_ITEMS"
}

known_habilitation() {
  call 11111 192.0.2.1 2026-12-01T10:00:00Z 40
  watch_at 2026-12-10T10:00:00Z
}

@test "the first run learns the history without opening an item" {
  call 11111 192.0.2.1 2026-11-01T10:00:00Z
  call 11111 198.51.100.1 2026-12-09T10:00:00Z
  watch_at 2026-12-10T10:00:00Z
  assert_equal "$status" 1
  assert_equal "$output" "aucun changement"
  assert_equal "$(item_count)" 0
}

@test "a call from an unknown operator opens an item with the facts" {
  known_habilitation
  call 11111 203.0.113.1 2026-12-10T10:20:00Z 3
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$output" "items : 1 créés"
  assert_equal "$(item 11111 .status)" waiting
  assert_contains "$(item 11111 .title)" "nouvel hébergeur : Other Hosting SAS (France)"
  assert_contains "$(item 11111 '.links[0]')" "https://datapass.api.gouv.fr/demandes/11111"
  assert_contains "$(item 11111 .description)" "API Entreprise"
  assert_contains "$(item 11111 .description)" '| `203.0.113.1` | France | Other Hosting SAS | 3 | 10/12/2026 à 10:20 |'
  assert_contains "$(item 11111 .description)" "Google LLC, France (100 %)"
  assert_equal "$(item 11111 .notified)" 0
}

@test "a new foreign country stands out and rings the chat" {
  known_habilitation
  call 11111 198.51.100.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$(item 11111 .title)" "nouveau pays : États-Unis"
  assert_contains "$(item 11111 .description)" "pays étranger jamais vu"
  assert_equal "$(item 11111 .notified)" 1
}

@test "another IP of a known operator in the same country opens nothing" {
  known_habilitation
  call 11111 192.0.2.2 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$output" "aucun changement"
  assert_equal "$(item_count)" 0
}

@test "a known operator under another company name opens nothing" {
  known_habilitation
  call 11111 192.0.2.50 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$(item_count)" 0
}

@test "an IP of unknown country is no new country when the operator is known" {
  known_habilitation
  call 11111 192.0.2.99 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$(item_count)" 0
}

@test "an habilitation that never called opens an item at its first call" {
  watch_at 2026-12-10T10:00:00Z
  call 11111 192.0.2.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$(item 11111 .title)" "pour la première fois"
}

@test "calls after months of silence open an item, even from a known IP" {
  call 11111 192.0.2.1 2026-08-01T10:00:00Z 40
  watch_at 2026-12-10T10:00:00Z
  call 11111 192.0.2.1 2026-12-10T10:20:00Z 2
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$(item 11111 .title)" "après 4 mois de silence"
  assert_contains "$(item 11111 .description)" '| Google LLC | 2 |'
}

@test "an habilitation approved between two runs is seen from its first call" {
  known_habilitation
  echo "22222 particulier" >> "$PRODUCTION/population"
  call 22222 192.0.2.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$(item 22222 .title)" "pour la première fois"
}

@test "an habilitation that lost its IP list brings its history without an item" {
  known_habilitation
  call 22222 198.51.100.1 2026-11-10T10:20:00Z
  call 22222 198.51.100.1 2026-12-10T10:20:00Z
  echo "22222 particulier" >> "$PRODUCTION/population"
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$(item_count)" 0
}

@test "an habilitation that got an IP list is no longer watched" {
  known_habilitation
  echo "22222 particulier" > "$PRODUCTION/population"
  call 11111 198.51.100.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$(item_count)" 0
}

@test "an archived item comes back only for another change, without the old one" {
  known_habilitation
  call 11111 203.0.113.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  set_item 11111 '.status = "done"'
  call 11111 203.0.113.1 2026-12-10T11:20:00Z
  watch_at 2026-12-10T12:00:00Z
  assert_equal "$(item 11111 .status)" done
  call 11111 198.51.100.1 2026-12-10T12:20:00Z
  watch_at 2026-12-10T13:00:00Z
  assert_equal "$output" "items : 1 rouverts"
  assert_contains "$(item 11111 .description)" "198.51.100.1"
  assert_not_contains "$(item 11111 .description)" "203.0.113.1"
}

@test "an item a session rewrote is left alone, its news kept for later" {
  known_habilitation
  call 11111 203.0.113.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  set_item 11111 '.description = "Script prêt"'
  call 11111 198.51.100.1 2026-12-10T11:20:00Z
  watch_at 2026-12-10T12:00:00Z
  assert_equal "$(item 11111 .description)" "Script prêt"
  set_item 11111 '.status = "done"'
  watch_at 2026-12-10T13:00:00Z
  assert_equal "$(item 11111 .status)" waiting
  assert_contains "$(item 11111 .description)" "198.51.100.1"
}

@test "an expired query is no absence of calls: they are read at a later run" {
  known_habilitation
  call 11111 198.51.100.1 2026-12-10T10:20:00Z
  touch "$PRODUCTION/expired"
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$status" 75
  assert_contains "$output" "requêtes expirées"
  assert_equal "$(item_count)" 0
  rm "$PRODUCTION/expired"
  watch_at 2026-12-10T12:00:00Z
  assert_equal "$output" "items : 1 créés"
}

@test "an habilitation whose queries always expire does not hide the others" {
  echo "22222 particulier" >> "$PRODUCTION/population"
  known_habilitation
  echo 22222 > "$PRODUCTION/expired-for"
  call 11111 198.51.100.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$output" "items : 1 créés"
  assert_contains "$(cat "$AGS_PRECHECK_WARNINGS")" "appels non lus pour 1 habilitation"
}

@test "a period with too many rows is read in smaller parts, each call once" {
  known_habilitation
  echo 7200 > "$PRODUCTION/longest-period"
  call 11111 203.0.113.1 2026-12-10T11:20:00Z 3
  call 11111 203.0.113.1 2026-12-10T17:20:00Z 4
  watch_at 2026-12-10T20:00:00Z
  assert_contains "$(item 11111 .description)" '| Other Hosting SAS | 7 |'
}

@test "an outis outage, an empty population or another empty list tag is not calm" {
  known_habilitation
  touch "$PRODUCTION/unreachable"
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$status" 75
  rm "$PRODUCTION/unreachable"
  : > "$PRODUCTION/population"
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$stderr" "population vide"
  echo "11111 entreprise" > "$PRODUCTION/population"
  echo "<TEXT_00000000>" > "$PRODUCTION/empty-list"
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$stderr" "EMPTY_LIST"
}

@test "a refused post is an error, retried at the next run" {
  known_habilitation
  call 11111 203.0.113.1 2026-12-10T10:20:00Z
  touch "$FAKE_NAVETTE_ITEMS.down"
  watch_at 2026-12-10T11:00:00Z
  assert_equal "$status" 2
  rm "$FAKE_NAVETTE_ITEMS.down"
  watch_at 2026-12-10T12:00:00Z
  assert_equal "$output" "items : 1 créés"
}

@test "no IP leaves the machine" {
  known_habilitation
  touch -t 202001010000 "$AGS_JOB_STATE_DIR/dbip-asn.mmdb"
  call 11111 203.0.113.1 2026-12-10T10:20:00Z
  watch_at 2026-12-10T11:00:00Z
  assert_contains "$(stub_calls curl)" "dbip-asn.mmdb"
  assert_not_contains "$(stub_calls curl)" "203.0.113.1"
  assert_contains "$(cat "$AGS_PRECHECK_WARNINGS")" "non mise à jour"
  assert_equal "$output" "items : 1 créés"
}
