#!/usr/bin/env bash
# Functional test for scripts/review-post.sh.
#
# Two properties carry this script. First, the previewed text and the posted
# text are built from one findings document through one path, so a diff between
# them would mean the user approved something other than what landed
# (REVIEW-14). Second, the head SHA pinned when the diff was fetched is re-read
# before the first write: an author who pushes mid-review moves every line an
# anchor points at, and posting anyway lands comments on a diff nobody read
# (REVIEW-11).
#
# The forge halves are asymmetric and the stubs capture that: GitHub takes the
# whole review as one submission, GitLab takes one POST per thread and answers
# 201 even when it dropped the position — which is why the script inspects the
# note type rather than the status.
set -euo pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
review_post_sh="$here/../scripts/review-post.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-review-post-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

bin="$work/bin"
mkdir -p "$bin"

# --- stub gh: logs every call, serves $CURRENT_HEAD for the head re-read, and
# --- captures a --input payload so the batched review can be asserted on.
cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'gh %s\n' "$*" >> "$CALL_LOG"
case "${1:-}" in
  api)
    if [[ "$*" == *".head.sha"* ]]; then echo "$CURRENT_HEAD"; exit 0; fi
    if [[ "$*" == *"/reviews"* ]]; then
      for ((i=1; i<=$#; i++)); do
        [[ "${!i}" == "--input" ]] && { j=$((i+1)); cp "${!j}" "$PAYLOAD_LOG"; }
      done
      echo '{"id":1}'; exit 0
    fi
    if [[ "$*" == *"/comments"* ]]; then echo '{"id":2}'; exit 0; fi
    echo "stub gh: unhandled api call: $*" >&2; exit 1 ;;
  pr)
    [[ "${2:-}" == comment ]] || { echo "stub gh: unhandled pr ${2:-}" >&2; exit 1; }
    for ((i=1; i<=$#; i++)); do
      [[ "${!i}" == "--body-file" ]] && { j=$((i+1)); cp "${!j}" "$SUMMARY_LOG"; }
    done
    echo "https://github.com/example/repo/pull/7#issuecomment-1" ;;
  *) echo "stub gh: unhandled command: ${1:-}" >&2; exit 1 ;;
esac
EOF

# --- stub glab: same, plus the DiffNote/DiscussionNote distinction. With
# --- $GL_DROP_POSITION=1 it answers the way GitLab does when the position was
# --- malformed — 201, but the note landed unanchored.
cat > "$bin/glab" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'glab %s\n' "$*" >> "$CALL_LOG"
[[ "${1:-}" == api ]] || { echo "stub glab: unhandled command: ${1:-}" >&2; exit 1; }
if [[ "$*" == *"/discussions"* ]]; then
  if [[ -n "${GL_FAIL_ON:-}" ]]; then
    n=$(( $(cat "$GL_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$GL_COUNT"
    [[ "$n" -eq "$GL_FAIL_ON" ]] && { echo "422 line_code can't be blank" >&2; exit 1; }
  fi
  for ((i=1; i<=$#; i++)); do
    [[ "${!i}" == "--input" ]] && { j=$((i+1)); cat "${!j}" >> "$PAYLOAD_LOG"; }
  done
  if [[ "${GL_DROP_POSITION:-0}" == 1 ]]; then
    echo '{"notes":[{"type":"DiscussionNote","position":null}]}'
  else
    echo '{"notes":[{"type":"DiffNote"}]}'
  fi
  exit 0
fi
if [[ "$*" == *"/notes"* ]]; then
  for ((i=1; i<=$#; i++)); do
    [[ "${!i}" == -F ]] && { j=$((i+1)); v="${!j}"; [[ "$v" == body=@* ]] && cp "${v#body=@}" "$SUMMARY_LOG"; }
  done
  echo '{"id":3}'; exit 0
fi
# The head re-read. With $GL_HEAD_ERROR set it fails the way glab does on an
# expired token: the forge's message on stderr and a non-zero exit.
[[ -z "${GL_HEAD_ERROR:-}" ]] || { echo "$GL_HEAD_ERROR" >&2; exit 1; }
printf '{"sha":"%s","diff_refs":{"head_sha":"%s"}}\n' "$CURRENT_HEAD" "$CURRENT_HEAD"
EOF

chmod +x "$bin/gh" "$bin/glab"
PATH="$bin:$PATH"
export PATH

export CALL_LOG="$work/calls.log"
export PAYLOAD_LOG="$work/payload.json"
export SUMMARY_LOG="$work/summary.md"
export CURRENT_HEAD="headsha1"

key() { sed -n "s/^$2=//p" <<<"$1"; }
reset_logs() { : > "$CALL_LOG"; : > "$PAYLOAD_LOG"; : > "$SUMMARY_LOG"; }

findings="$work/findings.json"
cat > "$findings" <<'EOF'
{
  "cr": {"url": "https://example/7", "headSha": "headsha1"},
  "summary": "Thanks, I'd like a second pair of eyes on the cache key before this lands.",
  "comments": [
    {"body": "Dropping the tenant here means two tenants share an entry.",
     "target": "line", "file": "src/cache.js", "startLine": 42, "endLine": 42,
     "side": "new", "origin": "reviewer"},
    {"body": "This whole block only runs when the flag is off.",
     "target": "line", "file": "src/flag.js", "startLine": 10, "endLine": 14,
     "side": "old", "origin": "agent"}
  ]
}
EOF
# The same review with two findings that have no line in the diff to sit on.
loose="$work/loose.json"
jq '.comments += [{"body": "Nothing covers the new branch.", "target": "changeset", "origin": "reviewer"},
                  {"body": "Reads as dead code now.", "target": "file", "file": "src/legacy.js", "origin": "agent"}]' \
  "$findings" > "$loose"

# The range's diff. src/cache.js adds new line 42, so its second hunk's old and
# new numbers differ; src/flag.js removes old lines 10-15; src/new-name.js is a
# rename whose edit also adds a line ahead of an unchanged one. The added line
# opening `++ ` and the removed one opening `-- ` read like file headers.
diffp="$work/range.diff"
cat > "$diffp" <<'EOF'
diff --git a/src/cache.js b/src/cache.js
--- a/src/cache.js
+++ b/src/cache.js
@@ -40,5 +40,6 @@ function key() {
 c40
 c41
+added42
 c42
 c43
 c44
@@ -80,4 +81,5 @@ function drop() {
 c80
--- c81
+++ c82
+c83
 c82
 c83
diff --git a/src/flag.js b/src/flag.js
--- a/src/flag.js
+++ b/src/flag.js
@@ -8,8 +8,2 @@ if (flag) {
 f8
 f9
-f10
-f11
-f12
-f13
-f14
-f15
diff --git a/src/old-name.js b/src/new-name.js
similarity index 90%
rename from src/old-name.js
rename to src/new-name.js
--- a/src/old-name.js
+++ b/src/new-name.js
@@ -1,4 +1,4 @@
+r1
 o1
 o2
-o3
 o4
EOF

# --- Preview: anchorable findings numbered, the rest listed as not posted -----
preview=$(bash "$review_post_sh" --preview --findings "$loose" --diff "$diffp")
[[ "$preview" == *"Inline threads (2)"* ]] || fail "preview: expected 2 inline threads"
[[ "$preview" == *"src/cache.js:42"* ]]    || fail "preview: missing the single-line anchor"
[[ "$preview" == *"src/flag.js:10-14"* ]]  || fail "preview: missing the multi-line range"
[[ "$(sed -n '/^## General comment/,/^## /p' <<<"$preview")" != *"Nothing covers"* ]] \
  || fail "preview: a finding with no line must not fold into the general comment: $preview"
grep -q '^## Not posted: no line to anchor to (2)' <<<"$preview" || fail "preview: the unanchored findings are listed as not posted: $preview"
grep -q '^- src/legacy.js: Reads as dead code now.' <<<"$preview" || fail "preview: an unanchored finding is named with its file: $preview"
ok "preview: anchors what it can, and lists what has no line as not posted (REVIEW-08)"

reset_logs
rc=0
out=$(bash "$review_post_sh" --post --findings "$loose" --diff "$diffp" \
        --forge github --project example/repo --cr 7 2>/dev/null) || rc=$?
[[ $rc -ne 0 && "$(key "$out" POST_ERROR)" == unanchored:*"src/legacy.js"* ]] || fail "a finding with no line refuses the post: $out"
[[ ! -s "$CALL_LOG" ]] || fail "nothing is posted when a finding has no line: $(cat "$CALL_LOG")"
ok "post: a findings file holding a finding with no line is refused before anything posts"

# --- GitHub: the whole review posts as one submission ------------------------
reset_logs
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge github --project example/repo --cr 7)
[[ "$(key "$out" POSTED_INLINE)" == 2 ]]  || fail "GitHub: POSTED_INLINE=$(key "$out" POSTED_INLINE)"
[[ "$(key "$out" POSTED_SUMMARY)" == 1 ]] || fail "GitHub: POSTED_SUMMARY=$(key "$out" POSTED_SUMMARY)"
[[ "$(grep -c '/pulls/7/reviews' "$CALL_LOG")" -eq 1 ]] \
  || fail "GitHub: expected exactly one batched review call"
[[ "$(grep -c '/pulls/7/comments' "$CALL_LOG")" -eq 0 ]] \
  || fail "GitHub: batched path should not also post individual comments"
ok "GitHub: batches the review into one submission (REVIEW-12)"

[[ "$(jq -r '.event' "$PAYLOAD_LOG")" == COMMENT ]] \
  || fail "GitHub: event should be COMMENT, not a recorded verdict"
[[ "$(jq -r '.commit_id' "$PAYLOAD_LOG")" == headsha1 ]] || fail "GitHub: commit_id not the pinned head"
[[ "$(jq -r '.comments | length' "$PAYLOAD_LOG")" == 2 ]] || fail "GitHub: wrong comment count"
[[ "$(jq -r '.comments[0].side' "$PAYLOAD_LOG")" == RIGHT ]] || fail "GitHub: new side should map to RIGHT"
[[ "$(jq -r '.comments[1].side' "$PAYLOAD_LOG")" == LEFT ]]  || fail "GitHub: old side should map to LEFT"
[[ "$(jq -r '.comments[1].start_line' "$PAYLOAD_LOG")" == 10 ]] || fail "GitHub: multi-line start_line"
[[ "$(jq -r '.comments[1].line' "$PAYLOAD_LOG")" == 14 ]] || fail "GitHub: multi-line line should be the last"
ok "GitHub: never records a verdict, and maps old/new onto LEFT/RIGHT"

# The review body is the reviewer's general comment, byte for byte (REVIEW-14).
[[ "$(jq -r '.body' "$PAYLOAD_LOG")" == "$(jq -r .summary "$findings")" ]] \
  || fail "GitHub: the review body is not the reviewer's general comment: $(jq -r .body "$PAYLOAD_LOG")"
ok "GitHub: the posted general comment is the reviewer's, verbatim (REVIEW-14)"

# --- GitHub: --index posts exactly one finding -------------------------------
reset_logs
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge github --project example/repo --cr 7 --index 1)
[[ "$(key "$out" POSTED_INLINE)" == 1 ]]  || fail "GitHub --index: POSTED_INLINE"
[[ "$(key "$out" POSTED_SUMMARY)" == 0 ]] || fail "GitHub --index: should not post the summary"
[[ "$(grep -c '/pulls/7/comments' "$CALL_LOG")" -eq 1 ]] \
  || fail "GitHub --index: expected one individual comment call"
ok "GitHub: --index posts one finding and leaves the rest (REVIEW-12)"

# --- GitLab: one POST per thread, then the summary note ----------------------
reset_logs
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge gitlab --project 'grp/sub/repo' --cr 7 \
        --base-sha basesha --start-sha startsha)
[[ "$(key "$out" POSTED_INLINE)" == 2 ]]  || fail "GitLab: POSTED_INLINE=$(key "$out" POSTED_INLINE)"
[[ "$(key "$out" POSTED_SUMMARY)" == 1 ]] || fail "GitLab: POSTED_SUMMARY"
[[ "$(grep -c '/discussions' "$CALL_LOG")" -eq 2 ]] || fail "GitLab: expected two discussion POSTs"
[[ "$(grep -c 'grp%2Fsub%2Frepo' "$CALL_LOG")" -ge 2 ]] \
  || fail "GitLab: nested project path not URL-encoded in place of :fullpath"
ok "GitLab: one POST per thread against the encoded project path"

first=$(jq -sr '.[0]' "$PAYLOAD_LOG")
[[ "$(jq -r '.position.position_type' <<<"$first")" == text ]] || fail "GitLab: position_type"
[[ "$(jq -r '.position.head_sha' <<<"$first")" == headsha1 ]]  || fail "GitLab: head_sha not the pinned head"
[[ "$(jq -r '.position.base_sha' <<<"$first")" == basesha ]]   || fail "GitLab: base_sha"
[[ "$(jq -r '.position.start_sha' <<<"$first")" == startsha ]] || fail "GitLab: start_sha"
[[ "$(jq -r '.position.new_line' <<<"$first")" == 42 ]] || fail "GitLab: new_line"
second=$(jq -sr '.[1]' "$PAYLOAD_LOG")
[[ "$(jq -r '.position.old_line' <<<"$second")" == 14 ]] || fail "GitLab: old side should set old_line"
[[ "$(jq -r '.position.new_line' <<<"$second")" == null ]] || fail "GitLab: old side should not set new_line"
ok "GitLab: the position pins all three SHAs and picks the side's line field"

# --- GitLab: which lines the position carries --------------------------------
# GitLab finds the line by both numbers when it is on both sides of the diff, and
# refuses the note when one is missing. An added line has no old number and a
# removed one no new number, whichever side the finding named.
position_of() { # <file> <side> <line> -> the posted position's paths and lines
  local f="$work/one.json"
  jq --arg f "$1" --arg s "$2" --argjson l "$3" \
    '.summary = "" | .comments = [{body:"b", target:"line", file:$f, startLine:$l, endLine:$l, side:$s}]' "$findings" > "$f"
  reset_logs
  bash "$review_post_sh" --post --findings "$f" --diff "$diffp" --forge gitlab --project example/repo --cr 7 \
    --base-sha basesha --start-sha startsha >/dev/null || { echo refused; return 0; }
  jq -r '.position | "\(.old_path) \(.old_line // "-") \(.new_path) \(.new_line // "-")"' "$PAYLOAD_LOG"
}
expect_position() { # <what> <want> <file> <side> <line>
  local got; got=$(position_of "$3" "$4" "$5")
  [[ "$got" == "$2" ]] || fail "GitLab: $1: want '$2', got '$got'"
}
expect_position "an added line carries new_line alone"    "src/cache.js - src/cache.js 42"  src/cache.js new 42
expect_position "a removed line carries old_line alone"   "src/cache.js 81 src/cache.js -"  src/cache.js old 81
expect_position "an unchanged line carries both numbers"  "src/cache.js 82 src/cache.js 84" src/cache.js new 84
expect_position "an unchanged line named on the old side carries both too" \
  "src/cache.js 82 src/cache.js 84" src/cache.js old 82
ok "GitLab: the position carries the numbers of the sides its line is on (REVIEW-08)"

expect_position "a renamed file's added line names both paths"     "src/old-name.js - src/new-name.js 1" src/new-name.js new 1
expect_position "a renamed file's unchanged line names both paths" "src/old-name.js 4 src/new-name.js 4" src/new-name.js new 4
expect_position "a renamed file's removed line names both paths"   "src/old-name.js 3 src/new-name.js -" src/new-name.js old 3
ok "GitLab: a renamed file's position carries its old path beside its new one"

# GitHub takes one line and a side: RIGHT for an added or unchanged line, LEFT
# for a removed one, with the file under the name it has in the PR.
jq '.summary = "" | .comments = [
  {body:"b", target:"line", file:"src/cache.js", startLine:84, endLine:84, side:"new"},
  {body:"b", target:"line", file:"src/new-name.js", startLine:3, endLine:3, side:"old"}]' "$findings" > "$work/gh-sides.json"
reset_logs
bash "$review_post_sh" --post --findings "$work/gh-sides.json" --diff "$diffp" --forge github --project example/repo --cr 7 >/dev/null
[[ "$(jq -r '.comments[] | "\(.path) \(.side) \(.line)"' "$PAYLOAD_LOG")" == $'src/cache.js RIGHT 84\nsrc/new-name.js LEFT 3' ]] \
  || fail "GitHub: an unchanged line and a renamed file's removed line: $(cat "$PAYLOAD_LOG")"
ok "GitHub: a line and a side place an unchanged line and a renamed file's removed line"

# --- GitLab: a dropped position is a failure, not a posted comment -----------
reset_logs
GL_DROP_POSITION=1
export GL_DROP_POSITION
set +e
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge gitlab --project example/repo --cr 7 \
        --base-sha basesha --start-sha startsha 2>/dev/null)
rc=$?
set -e
unset GL_DROP_POSITION
[[ $rc -ne 0 ]] || fail "GitLab: expected a non-zero exit when the position was dropped"
[[ "$(key "$out" POST_ERROR)" == *"unanchored"* ]] || fail "GitLab: expected an unanchored POST_ERROR, got: $out"
ok "GitLab: a 201 that dropped the position is reported, not counted as posted"

# --- The head moved since the review was taken -------------------------------
reset_logs
CURRENT_HEAD="headsha2"
set +e
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge github --project example/repo --cr 7 2>/dev/null)
rc=$?
set -e
CURRENT_HEAD="headsha1"
[[ $rc -ne 0 ]] || fail "expected a non-zero exit when the head moved"
[[ "$(key "$out" POST_ERROR)" == head-moved* ]] || fail "expected a head-moved POST_ERROR, got: $out"
[[ "$(grep -c 'reviews\|comments' "$CALL_LOG")" -eq 0 ]] \
  || fail "posted despite the head having moved"
ok "a moved head refuses before anything is written (REVIEW-11)"

# --- An auth failure on the GitLab head re-read carries the forge's text -------
# The skill routes a 401/403 as an auth failure (fail-fast-on-auth), which it can
# only do when the forge's message reaches POST_ERROR.
reset_logs
rc=0
out=$(GL_HEAD_ERROR="glab: 401 Unauthorized" bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge gitlab --project example/repo --cr 7 --base-sha b --start-sha s 2>/dev/null) || rc=$?
[[ $rc -ne 0 ]] || fail "expected a non-zero exit when the head re-read fails"
[[ "$(key "$out" POST_ERROR)" == "could not re-read the CR head: glab: 401 Unauthorized" ]] \
  || fail "GitLab: the head re-read's error should carry glab's message, got: $out"
[[ "$(grep -c 'discussions\|notes' "$CALL_LOG")" -eq 0 ]] || fail "posted despite the head re-read failing"
ok "GitLab: a failed head re-read reports the forge's error, so an auth failure is visible"

# --- A findings file with no pinned head is refused --------------------------
unpinned="$work/unpinned.json"
jq 'del(.cr.headSha)' "$findings" > "$unpinned"
set +e
out=$(bash "$review_post_sh" --post --findings "$unpinned" --diff "$diffp" \
        --forge github --project example/repo --cr 7 2>/dev/null)
rc=$?
set -e
[[ $rc -ne 0 ]] || fail "expected a non-zero exit with no pinned head"
[[ "$(key "$out" POST_ERROR)" == *"headSha"* ]] || fail "expected a headSha POST_ERROR, got: $out"
ok "an unpinned findings file is refused rather than posted against the live head"

# --- A review with nothing to say still posts its summary --------------------
reset_logs
empty="$work/empty.json"
jq '.comments = []' "$findings" > "$empty"
out=$(bash "$review_post_sh" --post --findings "$empty" --diff "$diffp" \
        --forge github --project example/repo --cr 7)
[[ "$(key "$out" POSTED_INLINE)" == 0 ]]  || fail "empty: POSTED_INLINE"
[[ "$(key "$out" POSTED_SUMMARY)" == 1 ]] || fail "empty: the summary should still post"
ok "a review with no inline findings still lands its summary"

# --- a line outside every hunk is not posted (REVIEW-08) ----------------------
# The forge rejects a thread on a line the diff doesn't show, and a comment
# with no line to sit on is not one anchor posts.
outside="$work/outside.json"
jq '.comments += [{"body": "Far from the change.", "target": "line",
      "file": "src/cache.js", "startLine": 400, "endLine": 400, "side": "new"}]' \
  "$findings" > "$outside"
preview=$(bash "$review_post_sh" --preview --findings "$outside" --diff "$diffp")
grep -q '^## Inline threads (2)' <<<"$preview" || fail "the out-of-hunk line should not be an inline thread: $preview"
grep -q '^- src/cache.js:400: Far from the change' <<<"$preview" \
  || fail "the out-of-hunk finding is listed as not posted, named with its line: $preview"
ok "a line outside every hunk is listed as not posted"

# --- a forge failure partway through says what already landed ---------------
reset_logs
export GL_COUNT="$work/gl-count" GL_FAIL_ON=2
rm -f "$GL_COUNT"
rc=0
out=$(bash "$review_post_sh" --post --findings "$findings" --diff "$diffp" \
        --forge gitlab --project group/repo --cr 7 --base-sha b --start-sha s) || rc=$?
unset GL_FAIL_ON
[ "$rc" -ne 0 ] || fail "a refused thread should fail the post: $out"
[ "$(key "$out" POSTED_INLINE)" = 1 ] || fail "the thread that landed before the failure should be counted: $out"
grep -q '^POST_ERROR=.*src/flag.js' <<<"$out" || fail "the error should name the refused thread: $out"
ok "a forge failure partway reports what already posted and which thread it refused"

echo "# all checks passed"
