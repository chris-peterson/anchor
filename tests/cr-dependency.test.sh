#!/usr/bin/env bash
# Functional test for scripts/cr-dependency.sh.
#
# Drives the real script against a stub `glab` that serves merge requests and
# projects from files and answers the dependency POST with whatever status a case
# sets, so what is asserted is the call GitLab gets, the outcome each status
# reads as, and whether `cr.updated` follows.
#
# The predecessor is named to GitLab by its global id, read from its own record,
# because the iid form 404s on an instance whose API sets the same link by id
# (#201); and a 404 from the POST reads as an instance without the API only
# where listing the CR's dependencies 404s as well.
#
# The load-bearing assertions are about the announcement. A link a subscriber
# never hears about leaves it holding a record read before the dependency existed
# (#192), so every `linked` outcome announces, once per run and after the link;
# and every outcome that changed nothing on the forge (already linked, refused,
# no API, an error) announces nothing. GitHub has no dependency between pull
# requests, so it makes no forge call and announces nothing either.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dep_sh="$here/../scripts/cr-dependency.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

if ! command -v jq >/dev/null 2>&1; then
  echo "# jq is not on PATH; skipping"
  echo "PASS"
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-cr-dependency-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

bin="$work/bin"
data="$work/data"
mkdir -p "$bin" "$data"

# The stub logs every call to $CALL_LOG. A GET is served from $DATA (a merge
# request in this project as here-<iid>.json, one elsewhere as <encoded
# path>-<iid>.json) and is a 404 where no file matches. The dependency POST
# answers $DATA/post-<blocking id> when that file holds a status, else
# $POST_STATUS, and listing a CR's dependencies answers $BLOCKS_STATUS; a
# failure prints GitLab's body on stdout and glab's `(HTTP <status>)` line on
# stderr, as the real CLI does.
cat > "$bin/glab" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "glab $*" >> "$CALL_LOG"
[[ "${1:-}" == api ]] || { echo "stub glab: unhandled command: $*" >&2; exit 1; }
shift
method=GET path="" blocking=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -F) case "$2" in blocking_merge_request_i*=*) blocking="${2#*=}" ;; esac; shift 2 ;;
    *)  path="$1"; shift ;;
  esac
done
answer() {
  local status="$1" body="$2"
  printf '%s' "$body"
  [[ "$status" == 2* ]] && exit 0
  echo "glab: $status (HTTP $status)" >&2
  exit 1
}
serve() { [[ -f "$DATA/$1" ]] && answer 200 "$(cat "$DATA/$1")"; answer 404 '{"message":"404 Not found"}'; }
case "$method $path" in
  "POST projects/:fullpath/merge_requests/"*/blocks)
    status="$POST_STATUS"
    [[ ! -f "$DATA/post-$blocking" ]] || status=$(cat "$DATA/post-$blocking")
    answer "$status" '{"id":1}' ;;
  "GET projects/:fullpath/merge_requests/"*/blocks)
    answer "$BLOCKS_STATUS" '[]' ;;
  "GET projects/:fullpath/merge_requests/"*)
    serve "here-${path##*/}.json" ;;
  "GET projects/"*/merge_requests/*)
    rest="${path#projects/}"; serve "${rest%%/*}-${path##*/}.json" ;;
esac
echo "stub glab: unhandled call: $method $path" >&2
exit 1
EOF

# GitHub has nothing to set, so any call to gh is a failure of the test.
cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$CALL_LOG"
echo "stub gh: no call expected" >&2
exit 1
EOF

chmod +x "$bin/glab" "$bin/gh"
PATH="$bin:$PATH"
CALL_LOG="$work/calls.log"
DATA="$data"
POST_STATUS=201
BLOCKS_STATUS=200
export PATH CALL_LOG DATA POST_STATUS BLOCKS_STATUS

for name in github:github.com/o/r gitlab:gitlab.example.com/g/app; do
  git init --quiet -b main "$work/${name%%:*}"
  git -C "$work/${name%%:*}" remote add origin "https://${name#*:}.git"
done

url=https://gitlab.example.com/g/app/-/merge_requests/12
printf '{"id":9012,"iid":12,"web_url":"%s","title":"Use the new client"}\n' "$url" > "$data/here-12.json"
printf '{"id":9011,"iid":11,"web_url":"https://gitlab.example.com/g/app/-/merge_requests/11"}\n' > "$data/here-11.json"
printf '{"id":9010,"iid":10,"web_url":"https://gitlab.example.com/g/app/-/merge_requests/10"}\n' > "$data/here-10.json"
printf '{"id":4404,"iid":4,"web_url":"https://gitlab.example.com/g/lib/-/merge_requests/4"}\n' > "$data/g%2Flib-4.json"

# run <args...> — the script in the GitLab checkout (or GitHub with --forge
# github), with stdout, stderr and status captured on a fresh call log and with
# any per-predecessor POST statuses cleared.
run() {
  : > "$CALL_LOG"
  out=""; err=""; status=0
  local repo="$work/gitlab" a
  for a in "$@"; do [[ "$a" != github ]] || repo="$work/github"; done
  out="$(bash "$dep_sh" --repo "$repo" "$@" 2>"$work/err.txt")" || status=$?
  err="$(cat "$work/err.txt")"
  rm -f "$data"/post-*
}
announcements() { grep -c '^codes\.bridgeai\.anchor/' <<<"$out" || true; }
no_announcement() { [[ "$(announcements)" -eq 0 ]] || fail "$1 announced: $out"; }

# --- GitLab: a predecessor in this project is linked and announced -----------
run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 0 ]] || fail "non-zero on a link: $status $err"
grep -q '^RESOLVED_VIA=repo$' <<<"$out" || fail "no RESOLVED_VIA=repo: $out"
grep -q "^CR_URL=$url$" <<<"$out" || fail "no CR_URL: $out"
grep -q '^DEPENDENCY=11 linked$' <<<"$out" || fail "the link should read linked: $out"
grep -q '^DEPENDENCY_ENFORCED=1$' <<<"$out" || fail "a linked predecessor is enforced: $out"
grep -q '^glab api projects/:fullpath/merge_requests/11$' "$CALL_LOG" \
  || fail "the predecessor's record was not read: $(cat "$CALL_LOG")"
grep -q '^glab api -X POST projects/:fullpath/merge_requests/12/blocks -F blocking_merge_request_id=9011$' "$CALL_LOG" \
  || fail "the POST should name the predecessor by its global id: $(cat "$CALL_LOG")"
grep -q 'blocking_merge_request_iid\|blocking_project_id' "$CALL_LOG" \
  && fail "the iid form should not be sent: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "a link should announce once: $out"
grep -qxF "codes.bridgeai.anchor/cr.updated {\"uri\":\"$url\",\"title\":\"Use the new client\"}" <<<"$out" \
  || fail "wrong announcement: $out"
[[ "$(tail -n 1 <<<"$out")" == codes.bridgeai.anchor/cr.updated* ]] \
  || fail "the announcement should follow the link: $out"
ok "GitLab: a same-project predecessor is linked by its global id, and cr.updated follows with the CR's address and title"

# --- GitLab: a predecessor in another project --------------------------------
run --forge gitlab --cr 12 --on 'g/lib!4'
[[ "$status" -eq 0 ]] || fail "non-zero on a cross-project link: $status $err"
grep -q '^DEPENDENCY=g/lib!4 linked$' <<<"$out" || fail "cross-project link should read linked: $out"
grep -q '^glab api projects/g%2Flib/merge_requests/4$' "$CALL_LOG" \
  || fail "the predecessor should be read from its own project: $(cat "$CALL_LOG")"
grep -q '^glab api -X POST projects/:fullpath/merge_requests/12/blocks -F blocking_merge_request_id=4404$' "$CALL_LOG" \
  || fail "the cross-project POST should name the predecessor by its global id alone: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "a cross-project link should announce once: $out"
ok "GitLab: a predecessor in another project is linked by its global id, with no project id"

run --forge gitlab --cr 12 --on https://gitlab.example.com/g/lib/-/merge_requests/4
grep -q '^DEPENDENCY=https://gitlab.example.com/g/lib/-/merge_requests/4 linked$' <<<"$out" \
  || fail "a predecessor named by URL should link: $out $err"
grep -q 'blocking_merge_request_id=4404$' "$CALL_LOG" || fail "the URL's merge request was not read: $(cat "$CALL_LOG")"
ok "GitLab: a predecessor named by its web address reads like its full reference"

# --- The rest of the ladder changes nothing, so announces nothing ------------
POST_STATUS=409 run --forge gitlab --cr 12 --on '!11'
[[ "$status" -eq 0 ]] || fail "non-zero on an existing link: $status $err"
grep -q '^DEPENDENCY=!11 already-linked$' <<<"$out" || fail "409 should read already-linked: $out"
grep -q '^DEPENDENCY_ENFORCED=1$' <<<"$out" || fail "an existing link is still enforced: $out"
no_announcement "an existing link"
ok "409: already linked is enforced, and announces nothing since nothing changed"

POST_STATUS=404 BLOCKS_STATUS=404 run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 0 ]] || fail "non-zero on an instance without the API: $status $err"
grep -q '^DEPENDENCY=11 no-api$' <<<"$out" || fail "404 with no /blocks listing should read no-api: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "no-api is not enforced: $out"
grep -q '^glab api projects/:fullpath/merge_requests/12/blocks$' "$CALL_LOG" \
  || fail "a 404 should be checked against the /blocks listing: $(cat "$CALL_LOG")"
no_announcement "an instance without the API"
ok "404, and /blocks 404s too: no dependency API is reported unenforced, and announces nothing"

POST_STATUS=404 run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 70 ]] || fail "a 404 where the API answers should exit 70, got $status"
grep -q '^DEPENDENCY=11 error$' <<<"$out" || fail "a 404 where the API answers should read error, not no-api: $out"
grep -q '^DEPENDENCY_ERROR=GitLab answered 404 to making !12 depend on 11 (id 9011), though its dependency API answers' <<<"$err" \
  || fail "the 404 should be surfaced: $err"
no_announcement "a 404 where the API answers"
ok "404 from the POST alone is surfaced as an error, not degraded to no-api"

POST_STATUS=404 BLOCKS_STATUS=404 run --forge gitlab --cr 12 --on 11 --on 10
[[ "$(grep -c '^glab api projects/:fullpath/merge_requests/12/blocks$' "$CALL_LOG")" -eq 1 ]] \
  || fail "the /blocks listing should be asked once per run: $(cat "$CALL_LOG")"
ok "the /blocks listing is asked once per run, however many predecessors 404"

POST_STATUS=403 run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 0 ]] || fail "non-zero on a refused link: $status $err"
grep -q '^DEPENDENCY=11 refused$' <<<"$out" || fail "403 should read refused: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "a refused link is not enforced: $out"
no_announcement "a refused link"
ok "403: a refused link (tier or permission) is reported unenforced, and announces nothing"

POST_STATUS=500 run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 70 ]] || fail "a forge failure should exit 70, got $status"
grep -q '^DEPENDENCY=11 error$' <<<"$out" || fail "500 should read error: $out"
grep -q '^DEPENDENCY_ERROR=could not make !12 depend on 11: .*HTTP 500' <<<"$err" \
  || fail "the failure should be surfaced: $err"
no_announcement "a failed link"
ok "a status outside the ladder is an error, surfaced, and announces nothing"

# --- Several predecessors ----------------------------------------------------
run --forge gitlab --cr 12 --on 11 --on 10
grep -q '^DEPENDENCY=11 linked$' <<<"$out" || fail "the first link is missing: $out"
grep -q '^DEPENDENCY=10 linked$' <<<"$out" || fail "the second link is missing: $out"
grep -q 'blocks -F blocking_merge_request_id=9011$' "$CALL_LOG" || fail "the first predecessor's id is missing: $(cat "$CALL_LOG")"
grep -q 'blocks -F blocking_merge_request_id=9010$' "$CALL_LOG" || fail "the second predecessor's id is missing: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "two links are one update to the CR: $out"
ok "a CR blocked by two predecessors gets both links, and one announcement"

echo 403 > "$data/post-9010"
run --forge gitlab --cr 12 --on 11 --on 10
[[ "$status" -eq 0 ]] || fail "non-zero on a partial link: $status $err"
grep -q '^DEPENDENCY=10 refused$' <<<"$out" || fail "the refused link is missing: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "a partial link is not fully enforced: $out"
[[ "$(announcements)" -eq 1 ]] || fail "the link that landed should still announce: $out"
ok "one link landing and one refused announces the one that landed"

echo 500 > "$data/post-9010"
run --forge gitlab --cr 12 --on 11 --on 10
[[ "$status" -eq 70 ]] || fail "an error on one predecessor should exit 70, got $status"
[[ "$(announcements)" -eq 1 ]] || fail "a link that landed before an error should still announce: $out"
ok "an error on one predecessor still announces the link that landed"

# --- The dependent CR can't be read ------------------------------------------
run --forge gitlab --cr 99 --on 11
[[ "$status" -eq 70 ]] || fail "an unreadable CR should exit 70, got $status"
grep -q '^DEPENDENCY_ERROR=could not read merge request !99' <<<"$err" || fail "no error for an unreadable CR: $err"
grep -q 'POST' "$CALL_LOG" && fail "linked a CR it could not read: $(cat "$CALL_LOG")"
no_announcement "an unreadable CR"
ok "a dependent CR that can't be read stops before any link"

for ref in 'g/gone!3' 55; do
  run --forge gitlab --cr 12 --on "$ref"
  [[ "$status" -eq 70 ]] || fail "an unreadable predecessor ($ref) should exit 70, got $status"
  grep -qxF "DEPENDENCY=$ref error" <<<"$out" || fail "the unreadable predecessor should read error: $out"
  grep -qF "DEPENDENCY_ERROR=could not read predecessor $ref" <<<"$err" || fail "no error for $ref: $err"
  grep -q 'POST' "$CALL_LOG" && fail "linked a predecessor it could not read: $(cat "$CALL_LOG")"
  no_announcement "an unreadable predecessor"
done
ok "a predecessor that can't be read, here or in another project, is an error before any POST"

# --- GitHub ------------------------------------------------------------------
run --forge github --cr 12 --on 11
[[ "$status" -eq 0 ]] || fail "non-zero on GitHub: $status $err"
grep -q '^DEPENDENCY=11 not-supported$' <<<"$out" || fail "GitHub should read not-supported: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "GitHub does not enforce the order: $out"
[[ ! -s "$CALL_LOG" ]] || fail "GitHub should make no forge call: $(cat "$CALL_LOG")"
no_announcement "GitHub"
ok "GitHub: nothing to set, no forge call, nothing announced"

run --cr 12 --on 11
grep -q '^FORGE=gitlab$' <<<"$out" || fail "origin should name the forge: $out $err"
ok "without --forge, origin names it"

# --- Usage -------------------------------------------------------------------
for args in "--on 11" "--cr 12" "--cr x --on 11" "--cr 12 --on not-a-ref" "--cr 12 --on 11 --bogus"; do
  # shellcheck disable=SC2086 # the cases are word lists on purpose
  run --forge gitlab $args
  [[ "$status" -eq 64 ]] || fail "usage error expected for '$args', got $status"
  grep -q '^DEPENDENCY_ERROR=' <<<"$err" || fail "no DEPENDENCY_ERROR for '$args': $err"
  [[ ! -s "$CALL_LOG" ]] || fail "a usage error reached the forge for '$args'"
done
ok "usage errors exit 64 before any forge call"

echo "PASS"
