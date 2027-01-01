#!/usr/bin/env bash
# Render a review's findings into the exact text that will reach the change
# request, and — on a separate invocation — post it. Both halves build the
# bodies from the same findings file through the same code, so what the user
# approved in the preview is byte-for-byte what lands (CONFIRM-01..02).
#
# The findings file is JSON, and its `comments` entries use the DIFF contract's
# comment shape (SPEC.md "DIFF") so a comment the reviewer typed in the diff
# viewer and one the skill wrote are the same kind of object:
#
#   {
#     "cr":       {"url": "…", "headSha": "…"},
#     "summary":  "the reviewer's own general comment, verbatim; empty for none",
#     "comments": [
#       {"body": "…", "target": "line", "file": "src/x.js",
#        "startLine": 42, "endLine": 42, "side": "new", "origin": "reviewer"}
#     ]
#   }
#
# `target: "line"` with a file and a start line inside one of the diff's hunks
# is anchorable and posts as an inline thread. Nothing else posts. A comment is
# a request for a change or a question about a line, so one with no line to sit
# on (a `file` or `changeset` target, or a line outside every hunk, which the
# forge would reject) is not one: the preview lists it as not posted, and --post
# refuses a findings file that still holds one, rather than folding it into a
# comment of the agent's own. The hunks come from --diff, the range's unified
# diff review-cr.sh wrote, so the preview and the post sort the findings the
# same way.
#
# The summary is the reviewer's general comment, written by them and posted as
# they wrote it. Nothing is added to it, and an empty one posts nothing.
#
# Head-SHA guard: `cr.headSha` was pinned by review-cr.sh when the diff was
# fetched. A CR whose author pushes mid-review moves the lines out from under
# every anchor, so this re-reads the head before posting and refuses on a
# mismatch instead of landing comments on a diff nobody reviewed.
#
# Usage:
#   review-post.sh --preview  --findings <path> --diff <path>
#   review-post.sh --post     --findings <path> --diff <path> --forge <f> --project <p> --cr <n> \
#                             [--host <h>] [--base-sha <s>] [--start-sha <s>] \
#                             [--index <n|summary>]
#
# --index posts one finding (1-based, as numbered by --preview) or the summary
# alone; without it everything posts. On GitHub the everything case is a single
# batched review (`event: COMMENT`) so the author gets one notification rather
# than N; GitLab has no batch endpoint, so each thread is its own POST.
#
# Output (KEY=value on stdout):
#   POSTED_INLINE=<n>     inline threads that landed
#   POSTED_SUMMARY=<0|1>  whether the summary comment landed
#   POST_ERROR=<message>  on refusal or failure (with a non-zero exit), after
#                         the two counts above, so a post that failed partway
#                         says what already landed

set -euo pipefail

# shellcheck source=lib/tmpfile.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/tmpfile.sh"
# shellcheck source=lib/forge-cli.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/forge-cli.sh"

mode=""
findings=""
diff_file=""
forge=""
project=""
cr_iid=""
host=""
base_sha=""
start_sha=""
index=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --preview)    mode=preview; shift ;;
    --post)       mode=post; shift ;;
    --findings)   findings="${2:?--findings needs a path}"; shift 2 ;;
    --diff)       diff_file="${2:?--diff needs a path}"; shift 2 ;;
    --forge)      forge="${2:?--forge needs github|gitlab}"; shift 2 ;;
    --project)    project="${2:?--project needs a path}"; shift 2 ;;
    --cr)         cr_iid="${2:?--cr needs a number}"; shift 2 ;;
    --host)       host="${2:?--host needs a hostname}"; shift 2 ;;
    --base-sha)   base_sha="${2:?--base-sha needs a sha}"; shift 2 ;;
    --start-sha)  start_sha="${2:?--start-sha needs a sha}"; shift 2 ;;
    --index)      index="${2:?--index needs a number or 'summary'}"; shift 2 ;;
    *) echo "review-post.sh: unknown argument: $1" >&2; exit 64 ;;
  esac
done

[[ -n "$mode" ]] || { echo "review-post.sh: one of --preview / --post is required" >&2; exit 64; }
[[ -r "$findings" ]] || { echo "review-post.sh: cannot read findings file: $findings" >&2; exit 66; }
[[ -r "$diff_file" ]] || { echo "review-post.sh: --diff <path> is required: the range's unified diff, to check each line against its hunks" >&2; exit 64; }

posted_inline=0
posted_summary=0
fail() {
  if [[ "$mode" == post ]]; then
    echo "POSTED_INLINE=$posted_inline"
    echo "POSTED_SUMMARY=$posted_summary"
  fi
  echo "POST_ERROR=$*"
  exit 65
}

jq -e . "$findings" >/dev/null 2>&1 || fail "findings file is not valid JSON: $findings"

# --- Split the findings into anchored and unanchored --------------------------

# Each hunk as {file, side, from, to}: the new side's lines for "new", the old
# side's for "old". A line comment both forges accept sits inside one of these.
# A renamed file's old side goes by either name, since a viewer lists the file
# under its new one. $diff_lines gets every line of every hunk as `<old path>
# <new path> <old line> <new line>`, unit-separated, with the number empty on a
# side the line isn't on. Lines are counted off each hunk's header, so an added
# `++ x` or a removed `-- x` isn't taken for a file header.
diff_lines=$(anchor_tmpfile "cr-review-lines" tsv)
hunks=$(awk -v lines="$diff_lines" '
  function path(p) { sub(/\t$/, "", p); sub(/^[ab]\//, "", p); return p }
  function hunk(file, side, from, count) {
    if (count > 0) printf "{\"file\":\"%s\",\"side\":\"%s\",\"from\":%d,\"to\":%d}\n", file, side, from, from + count - 1
  }
  function row(l, r) { printf "%s\037%s\037%s\037%s\n", o, n, l, r > lines }
  oc > 0 || nc > 0 {
    c = substr($0, 1, 1)
    if (c == "+")       { row("", ns++); nc-- }
    else if (c == "-")  { row(os++, ""); oc-- }
    else if (c != "\\") { row(os++, ns++); oc--; nc-- }
    next
  }
  /^--- /     { o = path(substr($0, 5)); next }
  /^\+\+\+ /  { n = path(substr($0, 5))
                if (o == "/dev/null") o = n
                if (n == "/dev/null") n = o
                next }
  /^@@ / {
    split($2, a, ","); split($3, b, ",")
    os = substr(a[1], 2) + 0; oc = (a[2] == "" ? 1 : a[2] + 0)
    ns = substr(b[1], 2) + 0; nc = (b[2] == "" ? 1 : b[2] + 0)
    hunk(n, "new", ns, nc); hunk(o, "old", os, oc)
    if (o != n) hunk(n, "old", os, oc)
  }
' "$diff_file" | jq -s -c .)

# shellcheck disable=SC2016  # $c, $end, $side, $hunks are jq variables
anchorable='.target == "line" and (.file // "") != "" and (.startLine // 0) > 0
  and (. as $c | ($c.endLine // $c.startLine) as $end | ($c.side // "new") as $side
       | any($hunks[]; .file == $c.file and .side == $side
                       and .from <= $c.startLine and $end <= .to))'
anchored=$(jq -c --argjson hunks "$hunks" "[.comments[] | select($anchorable)]" "$findings")
loose=$(jq -c --argjson hunks "$hunks" "[.comments[] | select($anchorable | not)]" "$findings")
anchored_count=$(jq 'length' <<<"$anchored")

# The summary body is read once here, so every consumer (the preview, the
# standalone comment, the batched review's body) reads the same string.
summary=$(jq -r '.summary // ""' "$findings")
loose_count=$(jq 'length' <<<"$loose")
loose_list=$(jq -r 'map((.file // "the change") + (if (.startLine // 0) > 0 then ":" + (.startLine|tostring) else "" end)) | join(", ")' <<<"$loose")

# --- Preview ------------------------------------------------------------------

if [[ "$mode" == preview ]]; then
  echo "## Inline threads ($anchored_count)"
  echo
  if [[ "$anchored_count" -eq 0 ]]; then
    echo "_none_"
    echo
  else
    jq -r 'to_entries[] | "### \(.key + 1). \(.value.file):\(.value.startLine)\(if (.value.endLine // .value.startLine) != .value.startLine then "-" + ((.value.endLine)|tostring) else "" end) (\(.value.side // "new"))\n\n\(.value.body)\n"' <<<"$anchored"
  fi
  echo "## General comment"
  echo
  if [[ -z "$summary" ]]; then echo "_none_"; else printf '%s\n' "$summary"; fi
  if [[ "$loose_count" -gt 0 ]]; then
    echo
    echo "## Not posted: no line to anchor to ($loose_count)"
    echo
    jq -r '.[] | "- \(.file // "the change")\(if (.startLine // 0) > 0 then ":" + (.startLine|tostring) else "" end): \(.body | split("\n")[0])"' <<<"$loose"
  fi
  exit 0
fi

# --- Post ---------------------------------------------------------------------

[[ -n "$forge" && -n "$project" && -n "$cr_iid" ]] \
  || { echo "review-post.sh: --post needs --forge, --project, and --cr" >&2; exit 64; }

[[ "$loose_count" -eq 0 ]] \
  || fail "unanchored: $loose_count finding(s) have no line in the diff to sit on ($loose_list); a comment asks for a change or a clarification about a line, so take them out of the findings rather than posting them"

pinned=$(jq -r '.cr.headSha // ""' "$findings")
[[ -n "$pinned" ]] || fail "findings file carries no cr.headSha — re-run review-cr.sh rather than posting against an unpinned diff"

# GitLab's `glab api` expands :fullpath from the current git dir, which is the
# wrong project whenever the CR isn't the cwd repo's — substitute the encoded
# path instead. See guides/forge-cookbook.md, "Targeting a repo that isn't the
# working directory".
gl_project=$(jq -rn --arg p "$project" '$p | @uri')
gl_api() {
  local args=(api)
  [[ -n "$host" ]] && args+=(--hostname "$host")
  glab "${args[@]}" "$@"
}

case "$forge" in
  github) current=$(anchor_forge gh api "repos/${project}/pulls/${cr_iid}" --jq .head.sha) \
            || fail "could not re-read the CR head: $(head -1 <<<"$current")" ;;
  gitlab) head_err=$(anchor_tmpfile "cr-review-head" err)
          mr=$(gl_api "projects/${gl_project}/merge_requests/${cr_iid}" 2>"$head_err") \
            || fail "could not re-read the CR head: $(head -1 "$head_err")"
          current=$(jq -r '.diff_refs.head_sha // .sha // ""' <<<"$mr") \
            || fail "could not re-read the CR head: glab returned something other than JSON" ;;
  *) fail "unknown forge: $forge" ;;
esac

[[ "$current" == "$pinned" ]] \
  || fail "head-moved: the CR is now at ${current}, the review was taken at ${pinned} — re-run /anchor:review against the new head rather than anchoring to lines that have moved"

post_summary() {
  local path
  [[ -n "$summary" ]] || return 0
  path=$(anchor_tmpfile "cr-review-summary")
  printf '%s\n' "$summary" > "$path"
  case "$forge" in
    github) gh pr comment "$cr_iid" -R "$project" --body-file "$path" >/dev/null \
              || fail "the forge refused the summary comment" ;;
    gitlab) gl_api -X POST "projects/${gl_project}/merge_requests/${cr_iid}/notes" \
              -F "body=@${path}" >/dev/null \
              || fail "the forge refused the summary comment" ;;
  esac
  posted_summary=1
}

# The diff's own row for line <line> of <file> on <side>, in $diff_lines' shape.
diff_line() {
  awk -F'\037' -v f="$1" -v side="$2" -v l="$3" '
    side == "old" ? ($3 == l && ($1 == f || $2 == f)) : ($4 == l && $2 == f) { print; exit }' "$diff_lines"
}

# One inline thread, from a single findings entry passed as compact JSON.
post_one() {
  local entry="$1" path payload file start end gh_side
  # gh_side is GitHub's LEFT/RIGHT, which the contract's old/new maps onto; it
  # comes out of the same pass as the anchor so the two can't disagree.
  IFS=$'\t' read -r file start end gh_side < <(jq -r '
    [.file, .startLine, (.endLine // .startLine),
     (if (.side // "new") == "old" then "LEFT" else "RIGHT" end)] | @tsv' <<<"$entry")

  case "$forge" in
    github)
      path=$(anchor_tmpfile "cr-review-note")
      jq -r '.body' <<<"$entry" > "$path"
      local args=(-X POST "repos/${project}/pulls/${cr_iid}/comments"
                  -F "body=@${path}" -f "commit_id=${pinned}" -f "path=${file}"
                  -F "line=${end}" -f "side=${gh_side}")
      [[ "$start" != "$end" ]] && args+=(-F "start_line=${start}" -f "start_side=${gh_side}")
      gh api "${args[@]}" >/dev/null || fail "the forge refused the thread on ${file}:${end}"
      ;;
    gitlab)
      # A flat -F "position[...]" is silently dropped and the note lands
      # unanchored, so the position goes in as one JSON document.
      # GitLab finds the line by its number on each side it is on: the new one
      # alone for an added line, the old one alone for a removed line, both for an
      # unchanged one. Missing either, it refuses the note (`line_code can't be
      # blank`). A renamed file needs its old path too, or GitLab compares the new
      # one alone and sees an added file. The diff says which, not the finding.
      payload=$(anchor_tmpfile "cr-review-discussion" json)
      local old_path new_path old_line new_line at
      at=$(diff_line "$file" "$([[ "$gh_side" == LEFT ]] && echo old || echo new)" "$end")
      [[ -n "$at" ]] || fail "the diff has no line ${end} of ${file} to put the thread on"
      IFS=$'\x1f' read -r old_path new_path old_line new_line <<<"$at"
      jq -n --argjson e "$entry" \
        --arg base "$base_sha" --arg start_sha "$start_sha" --arg head "$pinned" \
        --arg op "$old_path" --arg np "$new_path" --arg ol "$old_line" --arg nl "$new_line" '
        {body: $e.body,
         position: ({position_type: "text", base_sha: $base,
                     start_sha: $start_sha, head_sha: $head,
                     new_path: $np, old_path: $op}
                    + (if $ol == "" then {} else {old_line: ($ol | tonumber)} end)
                    + (if $nl == "" then {} else {new_line: ($nl | tonumber)} end))}
      ' > "$payload"
      local out
      out=$(gl_api -X POST "projects/${gl_project}/merge_requests/${cr_iid}/discussions" \
              --input "$payload" -H "Content-Type: application/json") \
        || fail "the forge refused the thread on ${file}:${end}"
      # GitLab answers 201 for an unanchored note too, so confirm the position
      # survived rather than reporting a thread that landed at the bottom.
      [[ "$(jq -r '.notes[0].type // ""' <<<"$out")" == "DiffNote" ]] \
        || fail "GitLab dropped the position for ${file}:${end} — the note would have landed unanchored"
      ;;
  esac
  posted_inline=$((posted_inline + 1))
}

if [[ "$index" == "summary" ]]; then
  post_summary
elif [[ -n "$index" ]]; then
  entry=$(jq -c --argjson i "$index" '.[$i - 1] // empty' <<<"$anchored")
  [[ -n "$entry" ]] || fail "no anchored finding at index ${index} (there are ${anchored_count})"
  post_one "$entry"
elif [[ "$forge" == github && "$anchored_count" -gt 0 ]]; then
  # One batched review rather than N notifications. The review's own body is the
  # summary, so the separate summary comment is not also posted.
  payload=$(anchor_tmpfile "cr-review-batch" json)
  jq -n --arg commit "$pinned" --arg body "$summary" --argjson c "$anchored" '
    {commit_id: $commit, body: $body, event: "COMMENT",
     comments: [$c[]
       | (.endLine // .startLine) as $last
       | (if (.side // "new") == "old" then "LEFT" else "RIGHT" end) as $side
       | {path: .file, line: $last, side: $side, body: .body}
         + (if $last != .startLine
            then {start_line: .startLine, start_side: $side}
            else {} end)]}
  ' > "$payload"
  gh api -X POST "repos/${project}/pulls/${cr_iid}/reviews" --input "$payload" >/dev/null \
    || fail "the forge refused the batched review; nothing from it landed"
  posted_inline="$anchored_count"
  [[ -n "$summary" ]] && posted_summary=1
else
  while read -r entry; do
    [[ -z "$entry" ]] && continue
    post_one "$entry"
  done < <(jq -c '.[]' <<<"$anchored")
  post_summary
fi

echo "POSTED_INLINE=$posted_inline"
echo "POSTED_SUMMARY=$posted_summary"
