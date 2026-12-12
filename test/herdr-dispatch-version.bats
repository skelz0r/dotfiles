#!/usr/bin/env bats
#
# Heraldr embeds a copy of bin/herdr-dispatch and runs the Mac's one only
# when its VERSION is greater or equal: a change without a bump would
# leave the iPhone on its older copy, or let it replace a newer one.
#

load helpers

SCRIPT="bin/herdr-dispatch"
VERSION_GUARD_SINCE="9636a0047f21b3f8d30a61b90b37cca2db964a9f"

version_at() {
  git -C "$REPO_ROOT" show "$1:$SCRIPT" | sed -n 's/^VERSION="\(.*\)"$/\1/p'
}

version_in_worktree() {
  sed -n 's/^VERSION="\(.*\)"$/\1/p' "$REPO_ROOT/bin/herdr-dispatch"
}

newer_than() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" == "$1" ]]
}

@test "every commit that changes herdr-dispatch raises its VERSION" {
  git -C "$REPO_ROOT" cat-file -e "$VERSION_GUARD_SINCE^{commit}" || { echo "history before $VERSION_GUARD_SINCE missing: fetch the full history"; return 1; }
  local commit before after unbumped=()
  for commit in $(git -C "$REPO_ROOT" rev-list --no-merges "$VERSION_GUARD_SINCE..HEAD" -- "$SCRIPT"); do
    before="$(version_at "$commit^")"
    after="$(version_at "$commit")"
    newer_than "$after" "$before" || unbumped+=("$(git -C "$REPO_ROOT" log -1 --format='%h %s' "$commit") ($before -> $after)")
  done
  assert_equal "$(printf '%s\n' ${unbumped[@]+"${unbumped[@]}"})" ""
}

@test "an uncommitted change of herdr-dispatch raises its VERSION" {
  if git -C "$REPO_ROOT" diff --quiet HEAD -- "$SCRIPT"; then
    skip "herdr-dispatch unchanged since HEAD"
  fi
  newer_than "$(version_in_worktree)" "$(version_at HEAD)" || { echo "bin/herdr-dispatch changed without raising VERSION (still $(version_at HEAD))"; return 1; }
}
