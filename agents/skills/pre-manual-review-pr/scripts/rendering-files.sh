#!/usr/bin/env bash
#
# rendering-files.sh - Keep, from a list of paths, those that change a rendering
#

set -euo pipefail

DEFAULT_PATTERN='\.(s?css|sass|less|erb|haml|slim|html|vue|svelte|jsx|tsx)$|(^|/)app/(views|components|javascript|frontend|assets)/|(^|/)(templates|components|layouts)/|_controller\.[jt]s$|(^|/)config/locales/'

usage() {
  cat << EOF
Usage: $(basename "$0") < paths

Reads one path per line on stdin and prints those whose change can
alter what a screen shows: stylesheets, templates and views,
components, Stimulus controllers and interface JavaScript,
translations. Exits 1 when none matches.

Environment:
  RENDERING_PATTERN  extended regex replacing the default one, for a
                     repository laid out otherwise:
                     $DEFAULT_PATTERN

Options:
  -h, --help  Show this help message
EOF
}

[[ "${1:-}" != "-h" && "${1:-}" != "--help" ]] || { usage; exit 0; }
[[ $# -eq 0 ]] || { usage >&2; exit 2; }

grep -E "${RENDERING_PATTERN:-$DEFAULT_PATTERN}"
