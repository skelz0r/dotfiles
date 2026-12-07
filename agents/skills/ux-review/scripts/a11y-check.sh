#!/usr/bin/env bash
set -euo pipefail

AXE_VERSION="4.10.2"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/ux-review"
AXE_FILE="$CACHE_DIR/axe-$AXE_VERSION.min.js"

RED=$'\033[31m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RESET=$'\033[0m'

usage() {
  cat <<EOF
Usage: $(basename "$0") [--session <name>]

Run axe-core (WCAG 2 A and AA rules) on the page currently open in
agent-browser, after logging in and reaching the state to audit.

Prints one line per violation: impact, rule, node count, first selectors,
rule doc. Exits 1 when a critical or serious violation is found, 0
otherwise. axe-core $AXE_VERSION is cached in $CACHE_DIR.

Options:
  --session <name>  agent-browser session to audit
  -h, --help        show this help
EOF
}

session_args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --session)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      session_args=(--session "$2")
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

for cmd in agent-browser npm tar node; do
  command -v "$cmd" >/dev/null || { echo "${RED}missing: $cmd${RESET}" >&2; exit 2; }
done

if [[ ! -s "$AXE_FILE" ]]; then
  mkdir -p "$CACHE_DIR"
  workdir="$(mktemp -d)"
  trap 'rm -rf "$workdir"' EXIT
  (cd "$workdir" && npm pack -q "axe-core@$AXE_VERSION" >/dev/null && tar xzf "axe-core-$AXE_VERSION.tgz")
  cp "$workdir/package/axe.min.js" "$AXE_FILE"
fi

audit_js="$(cat "$AXE_FILE");
axe.run({ runOnly: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa'] }).then((result) =>
  JSON.stringify({
    url: location.href,
    violations: result.violations.map((v) => ({
      id: v.id,
      impact: v.impact,
      help: v.help,
      url: v.helpUrl,
      targets: v.nodes.map((n) => n.target.join(' ')),
    })),
  })
)"

raw="$(agent-browser "${session_args[@]}" eval "$audit_js")"

node "$(dirname "$0")/a11y-report.mjs" "$RED" "$YELLOW" "$GREEN" "$RESET" "$raw"
