#!/usr/bin/env bash
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
set -euo pipefail

HOST="${AI_USAGE_HOST:-ch405}"

usage() {
  cat << EOF
Usage: $(basename "$0")

SwiftBar (or xbar) plugin, run every 5 minutes: show in the menu bar
the AI subscription usage computed on $HOST, through
ssh $HOST '\$HOME/dotfiles/bin/ai-usage swiftbar'. Nothing is computed
here: the cache and the tokens stay on $HOST. Shows "$HOST ?" when the
host does not answer.

Install: link this file into the SwiftBar plugin folder (install.sh
does it when SwiftBar has one) and make "ssh -o BatchMode=yes $HOST
true" work without a password.

Environment:
  AI_USAGE_HOST   Host holding the cache (default: ch405)

Options:
  -h, --help    Show this help message
EOF
}

[[ "${1:-}" == "-h" || "${1:-}" == "--help" ]] && { usage; exit 0; }

errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT

if output="$(ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    "$HOST" '$HOME/dotfiles/bin/ai-usage swiftbar' 2> "$errors")" && [[ "$output" == *$'\n---\n'* ]]; then
  printf '%s\n' "$output"
  exit 0
fi

reason="$(grep -v '^[[:space:]]*$' "$errors" | tail -1 || true)"
[[ -n "$reason" ]] || reason="réponse inattendue de ai-usage swiftbar"
echo "$HOST ? | sfimage=gauge.medium color=gray"
echo "---"
echo "$HOST ne répond pas | color=gray"
printf '%s | color=gray size=11\n' "${reason//|//}"
echo "Réessayer | refresh=true"
