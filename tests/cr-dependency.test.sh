#!/usr/bin/env bash
# Functional test for scripts/cr-dependency.sh.
#
# Drives the real script against a stub `glab` that serves merge requests and
# projects from files and answers the dependency POST with whatever status a case
# sets, so what is asserted is the call GitLab gets, the outcome each status
# reads as, and whether `cr.updated` follows.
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
# path>-<iid>.json, a project as project-<encoded path>.json) and is a 404 where
# no file matches. The dependency POST answers $DATA/post-<blocking value> when
# that file holds a status, else $POST_STATUS; a failure prints GitLab's body on
# stdout and glab's `(HTTP <status>)` line on stderr, as the real CLI does.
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
  "GET projects/"*)
    serve "project-${path#projects/}.json" ;;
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
printf '{"id":77,"path_with_namespace":"g/lib"}\n' > "$data/project-g%2Flib.json"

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
grep -q '^glab api -X POST projects/:fullpath/merge_requests/12/blocks -F blocking_merge_request_iid=11$' "$CALL_LOG" \
  || fail "wrong POST: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "a link should announce once: $out"
grep -qxF "codes.bridgeai.anchor/cr.updated {\"uri\":\"$url\",\"title\":\"Use the new client\"}" <<<"$out" \
  || fail "wrong announcement: $out"
[[ "$(tail -n 1 <<<"$out")" == codes.bridgeai.anchor/cr.updated* ]] \
  || fail "the announcement should follow the link: $out"
ok "GitLab: a same-project predecessor is linked, and cr.updated follows with the CR's address and title"

# --- GitLab: a predecessor in another project --------------------------------
run --forge gitlab --cr 12 --on 'g/lib!4'
[[ "$status" -eq 0 ]] || fail "non-zero on a cross-project link: $status $err"
grep -q '^DEPENDENCY=g/lib!4 linked$' <<<"$out" || fail "cross-project link should read linked: $out"
grep -q '^glab api -X POST projects/:fullpath/merge_requests/12/blocks -F blocking_merge_request_iid=4 -F blocking_project_id=77$' "$CALL_LOG" \
  || fail "the cross-project POST should name the predecessor's project: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "a cross-project link should announce once: $out"
ok "GitLab: a predecessor in another project is linked through that project's id"

run --forge gitlab --cr 12 --on https://gitlab.example.com/g/lib/-/merge_requests/4
grep -q '^DEPENDENCY=https://gitlab.example.com/g/lib/-/merge_requests/4 linked$' <<<"$out" \
  || fail "a predecessor named by URL should link: $out $err"
grep -q 'blocking_project_id=77' "$CALL_LOG" || fail "the URL's project was not read: $(cat "$CALL_LOG")"
ok "GitLab: a predecessor named by its web address reads like its full reference"

# --- The rest of the ladder changes nothing, so announces nothing ------------
POST_STATUS=409 run --forge gitlab --cr 12 --on '!11'
[[ "$status" -eq 0 ]] || fail "non-zero on an existing link: $status $err"
grep -q '^DEPENDENCY=!11 already-linked$' <<<"$out" || fail "409 should read already-linked: $out"
grep -q '^DEPENDENCY_ENFORCED=1$' <<<"$out" || fail "an existing link is still enforced: $out"
no_announcement "an existing link"
ok "409: already linked is enforced, and announces nothing since nothing changed"

POST_STATUS=404 run --forge gitlab --cr 12 --on 11
[[ "$status" -eq 0 ]] || fail "non-zero on an instance without the API: $status $err"
grep -q '^DEPENDENCY=11 no-api$' <<<"$out" || fail "404 should read no-api: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "no-api is not enforced: $out"
no_announcement "an instance without the API"
ok "404: no dependency API is reported unenforced, and announces nothing"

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
[[ "$(grep -c '/blocks' "$CALL_LOG")" -eq 2 ]] || fail "each predecessor gets its own POST: $(cat "$CALL_LOG")"
[[ "$(announcements)" -eq 1 ]] || fail "two links are one update to the CR: $out"
ok "two predecessors get a link each, and the CR one announcement"

echo 403 > "$data/post-10"
run --forge gitlab --cr 12 --on 11 --on 10
[[ "$status" -eq 0 ]] || fail "non-zero on a partial link: $status $err"
grep -q '^DEPENDENCY=10 refused$' <<<"$out" || fail "the refused link is missing: $out"
grep -q '^DEPENDENCY_ENFORCED=0$' <<<"$out" || fail "a partial link is not fully enforced: $out"
[[ "$(announcements)" -eq 1 ]] || fail "the link that landed should still announce: $out"
ok "one link landing and one refused announces the one that landed"

echo 500 > "$data/post-10"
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

run --forge gitlab --cr 12 --on 'g/gone!3'
[[ "$status" -eq 70 ]] || fail "an unreadable predecessor project should exit 70, got $status"
grep -q '^DEPENDENCY=g/gone!3 error$' <<<"$out" || fail "the unreadable predecessor should read error: $out"
no_announcement "an unreadable predecessor project"
ok "a predecessor project that can't be read is an error, and announces nothing"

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
