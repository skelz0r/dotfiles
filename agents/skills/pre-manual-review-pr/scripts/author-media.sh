#!/usr/bin/env bash
#
# author-media.sh - Download the media attached to a pull request
#

set -euo pipefail

ATTACHMENT_PATTERN='https://github\.com/user-attachments/assets/[0-9a-f-]+'

usage() {
  cat << EOF
Usage: $(basename "$0") PR DIRECTORY

PR is a URL (https://github.com/owner/name/pull/12) or owner/name#12.
Finds the github.com/user-attachments media (images and videos) of the
description, the comments and the review bodies of the pull request,
written by anyone but a bot, and downloads each into DIRECTORY. Prints
a JSON array, one entry per media:

  url, alt        the attachment and its alt text (empty when none)
  source, author  the URL of the text holding it, and its writer
  posted_at       when the media first appeared in that text
  sha             the head of the pull request at that moment
  rendering_changed_since
                  the files of the pull request that change a
                  rendering (rendering-files.sh) and differ between
                  that head and the current one
  file, mime      the downloaded file, its media type
  status          ok, unsupported (a type or size navette refuses)
                  or unreadable (download refused)
  reason          why, when the status is not ok

The gh token is sent to github.com only, never to the host it
redirects to. Read-only: it never writes to GitHub.

Options:
  -h, --help  Show this help message
EOF
}

[[ "${1:-}" != "-h" && "${1:-}" != "--help" ]] || { usage; exit 0; }
[[ $# -eq 2 ]] || { usage >&2; exit 2; }

reference="$1"
directory="$2"

if [[ "$reference" =~ ^https://github\.com/([^/]+)/([^/]+)/pull/([0-9]+) ]]; then
  owner="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}" number="${BASH_REMATCH[3]}"
elif [[ "$reference" =~ ^([^/#]+)/([^/#]+)#([0-9]+)$ ]]; then
  owner="${BASH_REMATCH[1]}" name="${BASH_REMATCH[2]}" number="${BASH_REMATCH[3]}"
else
  echo "Not a pull request: $reference" >&2
  exit 2
fi

mkdir -p "$directory"

read -r -d '' QUERY << 'GRAPHQL' || true
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      url createdAt body
      author { __typename login }
      userContentEdits(first: 100) { nodes { editedAt diff } }
      comments(first: 100) { nodes {
        url createdAt body author { __typename login }
        userContentEdits(first: 100) { nodes { editedAt diff } } } }
      reviews(first: 100) { nodes {
        url createdAt body author { __typename login }
        userContentEdits(first: 100) { nodes { editedAt diff } } } }
      timelineItems(last: 100, itemTypes: [PULL_REQUEST_COMMIT, HEAD_REF_FORCE_PUSHED_EVENT]) { nodes {
        __typename
        ... on PullRequestCommit { commit { oid committedDate } }
        ... on HeadRefForcePushedEvent { createdAt beforeCommit { oid } } } }
    }
  }
}
GRAPHQL

pull_request="$(gh api graphql -f query="$QUERY" -F owner="$owner" -F name="$name" -F number="$number" \
  --jq '.data.repository.pullRequest')"

candidates="$(jq --arg pattern "$ATTACHMENT_PATTERN" '
  def attachments:
    [ (scan("!\\[([^\\]]*)\\]\\((" + $pattern + ")\\)") | {alt: .[0], url: .[1]}),
      (scan("<(?:img|video)[^>]*>") as $tag
        | ($tag | [scan("src=\"(" + $pattern + ")\"")] | first | first) as $url
        | select($url)
        | {alt: ([$tag | scan("alt=\"([^\"]*)\"")] | first | first // ""), url: $url}),
      (scan($pattern) | {alt: "", url: .}) ];
  def first_seen($text; $url):
    ([$text.userContentEdits.nodes[] | select((.diff // "") | contains($url))] | sort_by(.editedAt) | first | .editedAt)
      // $text.createdAt;
  def head_at($at):
    ([.timelineItems.nodes[] | select(.__typename == "HeadRefForcePushedEvent" and .createdAt > $at)]
      | sort_by(.createdAt) | first | .beforeCommit.oid)
    // ([.timelineItems.nodes[] | select(.__typename == "PullRequestCommit") | .commit
         | select(.committedDate <= $at)] | last | .oid)
    // ([.timelineItems.nodes[] | select(.__typename == "PullRequestCommit") | .commit] | first | .oid);
  . as $pr
  | [ $pr, $pr.comments.nodes[], $pr.reviews.nodes[] ]
  | map(select(.author.__typename != "Bot" and (.body // "") != ""))
  | [ .[] as $text
      | $text.body | attachments | .[]
      | . + {source: $text.url, author: $text.author.login, posted_at: first_seen($text; .url)} ]
  | reduce .[] as $media ([];
      if any(.[]; .url == $media.url) then
        map(if .url == $media.url and .alt == "" then .alt = $media.alt else . end)
      else . + [$media] end)
  | map(. + {sha: ($pr | head_at(.posted_at))})
' <<< "$pull_request")"

head="$(gh api "repos/$owner/$name/pulls/$number" --jq '.head.sha')"
rendering="$(gh api --paginate "repos/$owner/$name/pulls/$number/files" --jq '.[].filename' \
  | "$(dirname "$0")/rendering-files.sh" || true)"

blob_at() {
  gh api "repos/$owner/$name/contents/$1?ref=$2" --jq '.sha' 2> /dev/null || echo missing
}

changed_since() {
  local sha="$1" path changed=()
  [[ "$sha" != "$head" ]] || { echo '[]'; return; }
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    [[ "$(blob_at "$path" "$sha")" == "$(blob_at "$path" "$head")" ]] || changed+=("$path")
  done <<< "$rendering"
  jq -cn '$ARGS.positional' --args ${changed[@]+"${changed[@]}"}
}

changes="{}"
while IFS= read -r sha; do
  changes="$(jq --arg sha "$sha" --argjson files "$(changed_since "$sha")" '. + {($sha): $files}' <<< "$changes")"
done < <(jq -r '[.[].sha] | unique | .[]' <<< "$candidates")
candidates="$(jq --argjson changes "$changes" 'map(. + {rendering_changed_since: $changes[.sha]})' <<< "$candidates")"

token="$(gh auth token)"

extension_of() {
  case "$1" in
    image/png) echo png ;;
    image/jpeg) echo jpg ;;
    image/gif) echo gif ;;
    image/webp) echo webp ;;
    video/mp4) echo mp4 ;;
    video/webm) echo webm ;;
    *) return 1 ;;
  esac
}

limit_of() {
  case "$1" in
    video/*) echo $((100 * 1024 * 1024)) ;;
    *) echo $((20 * 1024 * 1024)) ;;
  esac
}

results="[]"
index=0
while IFS= read -r media; do
  index=$((index + 1))
  url="$(jq -r '.url' <<< "$media")"
  [[ "$url" =~ ^${ATTACHMENT_PATTERN}$ ]] || continue
  file="$directory/media-$index"
  status=ok reason="" mime=""
  if ! printf 'Authorization: token %s\n' "$token" \
    | curl -sSfL --max-time 120 --max-filesize $((100 * 1024 * 1024)) -H @- -o "$file" "$url" 2> /dev/null; then
    status=unreadable reason="download refused"
    rm -f "$file"
    file=""
  else
    mime="$(file -b --mime-type "$file")"
    if ! extension="$(extension_of "$mime")"; then
      if [[ "$mime" == image/* || "$mime" == video/* ]]; then
        status=unsupported reason="$mime not accepted by navette"
      else
        status=unreadable reason="got $mime instead of a media"
        rm -f "$file"
        file=""
      fi
    elif (($(wc -c < "$file") > $(limit_of "$mime"))); then
      status=unsupported reason="over the navette size limit"
    else
      mv "$file" "$file.$extension"
      file="$file.$extension"
    fi
  fi
  results="$(jq --argjson media "$media" --arg file "$file" --arg mime "$mime" \
    --arg status "$status" --arg reason "$reason" \
    '. + [$media + {file: $file, mime: $mime, status: $status, reason: $reason}]' <<< "$results")"
done < <(jq -c '.[]' <<< "$candidates")

jq . <<< "$results"
