#!/usr/bin/env bash
# Functional test for scripts/review-cr.sh, plus the git-range header overrides
# review-diff.sh grew for it (DIFF-19).
#
# The interesting behavior is all about reviewing a change *this checkout is not
# on*: the head arrives through the forge's CR ref namespace rather than a
# branch, the SHAs that a line anchor pins to come from the forge rather than
# from local git, and host/project are read off the CR's own URL because an
# argument can name a CR in another project entirely.
#
# Drives the real script against a local bare remote and stub `gh` / `glab`
# binaries. The remote path embeds `github.com` / `gitlab.com` as a directory
# component because forge detection matches on the origin URL.
set -euo pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
review_cr_sh="$here/../scripts/review-cr.sh"
review_diff_sh="$here/../scripts/review-diff.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-review-cr-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

bin="$work/bin"
mkdir -p "$bin"

# --- stub gh: serves $CR_JSON for `pr view`, a fixed login for `api user`.
cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# STUB_STDERR, when set, is written to stderr as the stub exits, the way gh
# 2.108.0 prints a `hint: … gh event listen` block after a successful pr view.
trap '[[ -z "${STUB_STDERR:-}" ]] || printf "%s\n" "$STUB_STDERR" >&2' EXIT
case "${1:-}" in
  pr)   case "${2:-}" in
          view) [[ -s "$CR_JSON" ]] || { echo "no pull requests found" >&2; exit 1; }
                cat "$CR_JSON" ;;
          list) if [[ "$*" != *--head* ]]; then
                  if [[ -s "${CR_LIST:-}" ]]; then cat "$CR_LIST"; else echo '[]'; fi
                elif [[ -s "$CR_JSON" ]]; then echo '[{"number":7}]'; else echo '[]'; fi ;;
          *) echo "stub gh: unhandled pr $2" >&2; exit 1 ;;
        esac ;;
  api)  case "${2:-}" in
          user)    if [[ "$*" == *--jq* ]]; then echo "$FORGE_SELF"; else printf '{"login":"%s"}\n' "$FORGE_SELF"; fi ;;
          graphql) if [[ -s "${THREADS_JSON:-}" ]]; then cat "$THREADS_JSON"
                   else echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[]}}}}}'; fi ;;
          *) echo "stub gh: unhandled api $2" >&2; exit 1 ;;
        esac ;;
  *) echo "stub gh: unhandled command: ${1:-}" >&2; exit 1 ;;
esac
EOF

# --- stub glab: same contract on the MR side.
cat > "$bin/glab" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# STUB_STDERR, when set, is written to stderr as the stub exits, the way gh
# 2.108.0 prints a `hint: … gh event listen` block after a successful pr view.
trap '[[ -z "${STUB_STDERR:-}" ]] || printf "%s\n" "$STUB_STDERR" >&2' EXIT
case "${1:-}" in
  mr)   case "${2:-}" in
          view) [[ -s "$CR_JSON" ]] || { echo "no open merge request" >&2; exit 1; }
                cat "$CR_JSON" ;;
          list) if [[ "$*" != *--source-branch* ]]; then
                  if [[ -s "${CR_LIST:-}" ]]; then cat "$CR_LIST"; else echo '[]'; fi
                elif [[ -s "$CR_JSON" ]]; then echo '[{"iid":7}]'; else echo '[]'; fi ;;
          *) echo "stub glab: unhandled mr $2" >&2; exit 1 ;;
        esac ;;
  api)  case "$*" in
          "api user") printf '{"username":"%s"}\n' "$FORGE_SELF" ;;
          *discussions*) if [[ -s "${THREADS_JSON:-}" ]]; then cat "$THREADS_JSON"; else echo '[]'; fi ;;
          *) echo "stub glab: unhandled $*" >&2; exit 1 ;;
        esac ;;
  *) echo "stub glab: unhandled command: ${1:-}" >&2; exit 1 ;;
esac
EOF

chmod +x "$bin/gh" "$bin/glab"
PATH="$bin:$PATH"
export PATH

export CR_JSON="$work/cr.json"
export FORGE_SELF="reviewer"

key() { sed -n "s/^$2=//p" <<<"$1"; }

# Build a repo whose origin reads as <host>, with a CR head published under the
# forge's ref namespace rather than as a branch — the shape a fork-sourced CR
# arrives in, and the one the script has to reach without a checkout.
# Echoes "<repo> <base-sha> <head-sha>".
make_repo() {
  local host=$1 name=$2 ns=$3 iid=$4 remote repo base head
  remote="$work/remotes/$name/$host/example/repo.git"
  repo="$work/repos/$name"
  mkdir -p "$(dirname "$remote")" "$(dirname "$repo")"
  git init --quiet --bare "$remote"
  git init --quiet -b main "$repo"
  git -C "$repo" config user.email "test@example.com"
  git -C "$repo" config user.name "Test"
  git -C "$repo" config commit.gpgsign false
  printf 'seed\n' > "$repo/seed.txt"
  git -C "$repo" add -A
  git -C "$repo" commit --quiet -m "seed"
  git -C "$repo" remote add origin "$remote"
  git -C "$repo" push --quiet -u origin main
  git -C "$repo" remote set-head origin main
  base=$(git -C "$repo" rev-parse HEAD)

  # The CR's own commits, pushed to the CR ref and then dropped locally, so the
  # only way back to them is the fetch the script performs.
  git -C "$repo" checkout --quiet -b contributor-work
  printf 'one\ntwo\nthree\n' > "$repo/feature.txt"
  git -C "$repo" add -A
  git -C "$repo" commit --quiet -m "Add the feature"
  head=$(git -C "$repo" rev-parse HEAD)
  git -C "$repo" push --quiet origin "HEAD:refs/${ns}/${iid}/head"
  git -C "$repo" checkout --quiet main
  git -C "$repo" branch --quiet -D contributor-work
  git -C "$repo" gc --quiet --prune=now 2>/dev/null || true

  echo "$repo $base $head"
}

gh_cr_json() {
  jq -n --arg head "$1" --arg base "$2" --arg author "$3" --arg state "$4" \
        --argjson draft "$5" '
    {number: 7, url: "https://github.com/example/repo/pull/7",
     title: "Add the feature", author: {login: $author}, isDraft: $draft,
     state: $state, headRefOid: $head, baseRefOid: $base,
     body: "Why this exists.\n"}' > "$CR_JSON"
}

gl_cr_json() {
  jq -n --arg head "$1" --arg base "$2" --arg author "$3" --arg state "$4" \
        --argjson draft "$5" '
    {iid: 7, web_url: "https://gitlab.com/example/repo/-/merge_requests/7",
     title: "Add the feature", author: {username: $author}, draft: $draft,
     state: $state, sha: $head,
     diff_refs: {base_sha: $base, start_sha: $base, head_sha: $head},
     description: "Why this exists.\n"}' > "$CR_JSON"
}

# --- GitHub: resolves, fetches the head, and pins the SHAs -------------------
read -r repo base head <<<"$(make_repo github.com gh pull 7)"
gh_cr_json "$head" "$base" contributor OPEN false
out=$(bash "$review_cr_sh" 7 --repo "$repo")

[[ "$(key "$out" FORGE)" == github ]]   || fail "GitHub: FORGE=$(key "$out" FORGE)"
[[ "$(key "$out" HOST)" == github.com ]] || fail "GitHub: HOST=$(key "$out" HOST)"
[[ "$(key "$out" PROJECT)" == example/repo ]] || fail "GitHub: PROJECT=$(key "$out" PROJECT)"
[[ "$(key "$out" CR_IID)" == 7 ]]       || fail "GitHub: CR_IID=$(key "$out" CR_IID)"
[[ "$(key "$out" CR_REF)" == "repo #7" ]] || fail "GitHub: CR_REF names the repo and the PR number: $(key "$out" CR_REF)"
[[ "$(key "$out" CR_AUTHOR)" == contributor ]] || fail "GitHub: CR_AUTHOR"
[[ "$(key "$out" CR_STATE)" == open ]]  || fail "GitHub: CR_STATE=$(key "$out" CR_STATE)"
[[ "$(key "$out" CR_HEAD_SHA)" == "$head" ]] || fail "GitHub: head not pinned"
[[ "$(key "$out" IS_OWN_CR)" == 0 ]]    || fail "GitHub: IS_OWN_CR should be 0"
[[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 1 ]] || fail "GitHub: someone else's CR without the section is unreviewed: $out"
[[ "$(cat "$(key "$out" REVIEW_DECISIONS_PATH)")" == '[]' ]] || fail "GitHub: a CR without the section has no decisions: $out"
ok "GitHub: resolves the CR and pins the head SHA"

# The head was pushed to refs/pull/7/head and deleted locally, so its presence
# proves the fetch reached the CR ref namespace rather than a branch.
git -C "$repo" rev-parse --verify --quiet "${head}^{commit}" >/dev/null \
  || fail "GitHub: CR head was not fetched into the checkout"
ok "GitHub: fetches the head through refs/pull/<n>/head with no branch checkout"

[[ "$(key "$out" OPEN_THREADS)" == 0 ]] || fail "GitHub: no threads -> OPEN_THREADS=0, got $(key "$out" OPEN_THREADS)"
export THREADS_JSON="$work/threads.json"
jq -n '{data:{repository:{pullRequest:{reviewThreads:{nodes:[
  {id:"T1", isResolved:false, path:"feature.txt", line:2,
   comments:{nodes:[{author:{login:"contributor"}, body:"why two?"}, {author:{login:"reviewer"}, body:"see above"}]}},
  {id:"T2", isResolved:false, path:"feature.txt", line:3,
   comments:{nodes:[{author:{login:"reviewer"}, body:"rename three"}]}},
  {id:"T3", isResolved:true, path:"feature.txt", line:1,
   comments:{nodes:[{author:{login:"contributor"}, body:"done"}]}}]}}}}}' > "$THREADS_JSON"
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" OPEN_THREADS)" == 2 && "$(key "$out" OPEN_THREADS_MINE)" == 1 ]] \
  || fail "GitHub: 2 open threads, 1 mine: $(grep OPEN_ <<<"$out")"
fb="$(key "$out" OPEN_FEEDBACK_PATH)"
[[ "$(jq -r '.[0] | "\(.author) \(.file):\(.line) \(.replies) \(.mine)"' "$fb")" == "contributor feature.txt:2 1 false" ]] \
  || fail "GitHub: open feedback shape: $(cat "$fb")"
unset THREADS_JSON
ok "GitHub: reports the open review threads, and which the user started"

diff_path="$(key "$out" DIFF_PATH)"
desc_path="$(key "$out" DESC_PATH)"
grep -q '^+one$' "$diff_path" || fail "GitHub: diff does not carry the CR's additions"
grep -q 'Why this exists' "$desc_path" || fail "GitHub: description not captured"
[[ "$(key "$out" CHANGED_FILES)" == 1 ]] || fail "GitHub: CHANGED_FILES=$(key "$out" CHANGED_FILES)"
ok "GitHub: writes the description and the range's diff"

findings="$(key "$out" FINDINGS_PATH)"
[[ "$(jq -r '.cr.headSha' "$findings")" == "$head" ]] \
  || fail "GitHub: findings file not seeded with the pinned head"
[[ "$(jq -r '.comments | length' "$findings")" == 0 ]] \
  || fail "GitHub: findings file should start empty"
ok "GitHub: seeds a findings file carrying the pinned head"

# --- The header overrides review-diff.sh grew for this (DIFF-19) -------------
range="$(key "$out" DIFF_RANGE)"
# Drive the dispatcher far enough to build the header, through a stub adapter
# that prints what it was handed instead of launching anything. An adapter is
# picked by mode, so the stub is a mode named `dump`.
mkdir -p "$work/fake-scripts/review/modes"
cp "$review_diff_sh" "$work/fake-scripts/review-diff.sh"
cp "$here/../scripts/announce.sh" "$work/fake-scripts/announce.sh"
cp -R "$here/../scripts/lib" "$work/fake-scripts/lib"
cat > "$work/fake-scripts/review/modes/dump.sh" <<'EOF'
emit_review() {
  echo "TITLE=$review_title"
  # Compacted so the assertion can read it off one KEY=value line; the computed
  # details are pretty-printed and a commit body spans lines.
  echo "DETAILS=$(jq -c . <<<"$review_details_json")"
  echo "REVIEW_VERDICT=approved"
}
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$bin/dump"
chmod +x "$bin/dump"

hdr=$(cd "$repo" && bash "$work/fake-scripts/review-diff.sh" --mode dump "$range" \
        --title 'Add the feature' --detail CR=https://example/7 --detail author=contributor)
[[ "$(key "$hdr" TITLE)" == "Add the feature" ]] \
  || fail "range mode ignored --title: $(key "$hdr" TITLE)"
[[ "$(jq -r '.[0].label' <<<"$(key "$hdr" DETAILS)")" == CR ]] \
  || fail "range mode ignored --detail"
[[ "$(jq -r '[.[] | select(.label == "commit")] | length' <<<"$(key "$hdr" DETAILS)")" == 0 ]] \
  || fail "overridden details still carry the local commit's rows"
ok "review-diff: git-range --title/--detail replace the local-HEAD header (DIFF-19)"

hdr=$(cd "$repo" && bash "$work/fake-scripts/review-diff.sh" --mode dump "$range")
[[ "$(jq -r '[.[] | select(.label == "commit")] | length' <<<"$(key "$hdr" DETAILS)")" == 1 ]] \
  || fail "without overrides the computed header should still describe the local commit"
ok "review-diff: without overrides the computed range header is unchanged"

# --- GitLab: diff_refs supply all three position SHAs ------------------------
read -r repo base head <<<"$(make_repo gitlab.com gl merge-requests 7)"
gl_cr_json "$head" "$base" contributor opened false
out=$(bash "$review_cr_sh" 7 --repo "$repo")

[[ "$(key "$out" FORGE)" == gitlab ]] || fail "GitLab: FORGE=$(key "$out" FORGE)"
[[ "$(key "$out" PROJECT)" == example/repo ]] || fail "GitLab: PROJECT=$(key "$out" PROJECT)"
[[ "$(key "$out" CR_REF)" == "repo !7" ]] || fail "GitLab: CR_REF names the repo and the MR number: $(key "$out" CR_REF)"
[[ "$(key "$out" CR_HEAD_SHA)" == "$head" ]]  || fail "GitLab: head not pinned"
[[ "$(key "$out" CR_BASE_SHA)" == "$base" ]]  || fail "GitLab: base not pinned"
[[ "$(key "$out" CR_START_SHA)" == "$base" ]] || fail "GitLab: start_sha not pinned"
git -C "$repo" rev-parse --verify --quiet "${head}^{commit}" >/dev/null \
  || fail "GitLab: CR head was not fetched into the checkout"
ok "GitLab: resolves the MR and pins all three position SHAs"

# --- The CLI's stderr is not part of what the script parses ------------------
# gh 2.108.0 follows a successful `pr view` with a hint on stderr. Folded into
# the captured JSON with `2>&1`, it made jq fail on the first line and stopped
# every review before it started.
export STUB_STDERR='hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:
    gh event listen --resource https://github.com/example/repo/pull/7'
read -r chatty_repo chatty_base chatty_head <<<"$(make_repo github.com chatty pull 7)"
gh_cr_json "$chatty_head" "$chatty_base" contributor OPEN false
out=$(bash "$review_cr_sh" 7 --repo "$chatty_repo" 2>/dev/null) || fail "GitHub: a hint on stderr stopped the resolve: $out"
[[ "$(key "$out" CR_IID)" == 7 && "$(key "$out" CR_HEAD_SHA)" == "$chatty_head" ]] \
  || fail "GitHub: a hint on stderr changed what resolved: $out"
gl_cr_json "$head" "$base" contributor opened false
out=$(bash "$review_cr_sh" 7 --repo "$repo" 2>/dev/null) || fail "GitLab: a notice on stderr stopped the resolve: $out"
[[ "$(key "$out" CR_IID)" == 7 && "$(key "$out" CR_HEAD_SHA)" == "$head" ]] \
  || fail "GitLab: a notice on stderr changed what resolved: $out"
unset STUB_STDERR
ok "a CLI that writes to stderr on success still resolves the CR, on both forges"

# --- A CR the invoking user wrote is reported as such ------------------------
gl_cr_json "$head" "$base" reviewer opened false
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" IS_OWN_CR)" == 1 ]] || fail "own CR not detected"
ok "reports IS_OWN_CR when the author is the authenticated user"

# --- The own CR's Review status: what has had no round yet --------------------
[[ "$(key "$out" REVIEW_STATUS_COMMITS)" == 1 ]] || fail "review status: commits counted: $out"
[[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 1 ]] || fail "review status: no section means unreviewed: $out"
[[ "$(key "$out" REVIEW_STATUS_OLDEST)" == "$head" ]] || fail "review status: oldest unreviewed"
[[ "$(key "$out" REVIEW_STATUS_FROM)" == "$base" ]] || fail "review status: the range starts at the oldest one's parent"
grep -q '^+one$' "$(key "$out" REVIEW_STATUS_DIFF_PATH)" || fail "review status: the diff holds the unreviewed commit"
ok "an own CR with no Review status section has every commit unreviewed"

patch=$(git -C "$repo" show --format= "$head" | git patch-id --stable | cut -d' ' -f1)
jq --arg p "$patch" '.description = "Why this exists.\n\n<!-- anchor:review-status {\"\($p)\":{\"rounds\":2,\"result\":\"approved\",\"v\":\"2.1.0\",\"notes\":[\"declined to split the parser\"]}} -->\n"' \
  "$CR_JSON" > "$CR_JSON.new"
mv "$CR_JSON.new" "$CR_JSON"
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 0 ]] || fail "review status: a recorded commit is reviewed: $out"
[[ -z "$(key "$out" REVIEW_STATUS_FROM)" ]] || fail "review status: nothing to range over"
[[ "$(cat "$(key "$out" REVIEW_DECISIONS_PATH)")" == '["declined to split the parser"]' ]] \
  || fail "review status: the recorded decisions reach the review: $out"
ok "a commit the section records is reviewed, and its decisions reach the review"

# --- A commit approved only when /anchor:commit made it is still unreviewed --
jq --arg p "$patch" '.description = "Why.\n\n<!-- anchor:review-status \({($p): {committed: {by: ["reviewer"], at: "2026-11-12T10:00:00Z"}}} | tojson) -->\n"' \
  "$CR_JSON" > "$CR_JSON.new"
mv "$CR_JSON.new" "$CR_JSON"
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 1 ]] || fail "review status: a commit approval is not a review: $out"
[[ "$(key "$out" REVIEW_STATUS_COMMITTED)" == 1 ]] || fail "review status: the commit approval is counted: $out"
[[ "$(key "$out" REVIEW_STATUS_COMMITTED_FIRST)" == 2026-11-12T10:00:00Z && "$(key "$out" REVIEW_STATUS_COMMITTED_LAST)" == 2026-11-12T10:00:00Z ]] \
  || fail "review status: the commit approvals' time range: $out"
ok "a commit approved only when it was made stays unreviewed, with when it was approved"

# --- A round with no version predates the commit mark, so it isn't trusted ---
jq --arg p "$patch" '.description = "Why.\n\n<!-- anchor:review-status \({($p): {rounds: 1, by: ["reviewer"], result: "approved", kind: "agent-assisted"}} | tojson) -->\n"' \
  "$CR_JSON" > "$CR_JSON.new"
mv "$CR_JSON.new" "$CR_JSON"
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 1 && "$(key "$out" REVIEW_STATUS_UNVERSIONED)" == 1 ]] \
  || fail "review status: a round with no version reads as unreviewed and is counted as unversioned: $out"
ok "a round recorded before rounds carried a version is read as unreviewed, and counted"

# --- Someone else's CR: a commit is reviewed once you reviewed it -------------
for by in '["ana"]' '["ana","reviewer"]'; do
  gl_cr_json "$head" "$base" contributor opened false
  jq --arg p "$patch" --argjson by "$by" '.description = "Why.\n\n<!-- anchor:review-status \({($p): {rounds: 1, by: $by, result: "approved", v: "2.1.0"}} | tojson) -->\n"' \
    "$CR_JSON" > "$CR_JSON.new"
  mv "$CR_JSON.new" "$CR_JSON"
  out=$(bash "$review_cr_sh" 7 --repo "$repo")
  want=$([[ "$by" == *reviewer* ]] && echo 0 || echo 1)
  [[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == "$want" ]] \
    || fail "someone else's CR reviewed by $by: want $want unreviewed: $out"
done
ok "on someone else's CR, only your own rounds count as reviewed"

# --- GitLab: open discussions, skipping system notes and resolved threads ----
export THREADS_JSON="$work/discussions.json"
jq -n '[
  {id:"D1", notes:[{system:false, resolvable:true, resolved:false, author:{username:"contributor"},
                    body:"is this right?", position:{new_path:"feature.txt", new_line:1}}]},
  {id:"D2", notes:[{system:false, resolvable:true, resolved:true, author:{username:"contributor"}, body:"fixed"}]},
  {id:"D3", notes:[{system:true, resolvable:false, resolved:false, author:{username:"bot"}, body:"added 1 commit"}]}]' > "$THREADS_JSON"
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" OPEN_THREADS)" == 1 && "$(key "$out" OPEN_THREADS_MINE)" == 0 ]] \
  || fail "GitLab: 1 open thread: $(grep OPEN_ <<<"$out")"
[[ "$(jq -r '.[0] | "\(.id) \(.file):\(.line)"' "$(key "$out" OPEN_FEEDBACK_PATH)")" == "D1 feature.txt:1" ]] \
  || fail "GitLab: open feedback shape"
unset THREADS_JSON
ok "GitLab: reports open discussions, skipping system notes and resolved ones"

# --- A merged CR still resolves, with its state reported ---------------------
gl_cr_json "$head" "$base" contributor merged false
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" CR_STATE)" == merged ]] || fail "CR_STATE=$(key "$out" CR_STATE)"
ok "reports a non-open state rather than resolving it away"

# --- A draft CR is reported so the skill can confirm before reviewing --------
gl_cr_json "$head" "$base" contributor opened true
out=$(bash "$review_cr_sh" 7 --repo "$repo")
[[ "$(key "$out" CR_DRAFT)" == true ]] || fail "CR_DRAFT=$(key "$out" CR_DRAFT)"
ok "reports the draft flag"

# --- No CR resolved: REVIEW_ERROR, non-zero, no half-populated block ---------
: > "$CR_JSON"
set +e
out=$(bash "$review_cr_sh" 999 --repo "$repo" 2>/dev/null)
rc=$?
set -e
[[ $rc -ne 0 ]] || fail "expected a non-zero exit when no CR resolves"
[[ -n "$(key "$out" REVIEW_ERROR)" ]] || fail "expected REVIEW_ERROR, got: $out"
[[ -z "$(key "$out" CR_IID)" ]] || fail "emitted CR_IID on the error path"
ok "no CR resolved -> REVIEW_ERROR and a non-zero exit"

# --- A head the fetch cannot reach fails loudly ------------------------------
gl_cr_json "0000000000000000000000000000000000000000" "$base" contributor opened false
set +e
out=$(bash "$review_cr_sh" 7 --repo "$repo" 2>/dev/null)
rc=$?
set -e
[[ $rc -ne 0 ]] || fail "expected a non-zero exit when the pinned head is unreachable"
[[ "$(key "$out" REVIEW_ERROR)" == *"head"* ]] || fail "expected a head-related REVIEW_ERROR, got: $out"
ok "a head the checkout cannot reach stops rather than reviewing the wrong range"

# --- A branch with no CR: the branch's own commits, and the local record -----
review_status_sh="$here/../scripts/review-status.sh"
add_commit() {
  printf '%s\n' "$2" > "$1/$2.txt"
  git -C "$1" add -A
  git -C "$1" commit --quiet -m "Add $2" ${3:+-m "$3"}
  git -C "$1" rev-parse HEAD
}
for host in github.com gitlab.com; do
  read -r repo base _ <<<"$(make_repo "$host" "local-$host" pull 7)"
  : > "$CR_JSON"
  git -C "$repo" checkout --quiet -b local-work
  first=$(add_commit "$repo" a "Because a.")
  second=$(add_commit "$repo" b)

  out=$(bash "$review_cr_sh" --repo "$repo")
  [[ "$(key "$out" HAS_CR)" == 0 ]] || fail "$host: a branch with no CR -> HAS_CR=0: $out"
  [[ -z "$(key "$out" CR_IID)" && -z "$(key "$out" CR_URL)" ]] || fail "$host: no CR, no CR_IID or CR_URL: $out"
  [[ "$(key "$out" CR_REF)" == "repo local-work" ]] || fail "$host: CR_REF names the repo and the branch: $(key "$out" CR_REF)"
  [[ "$(key "$out" CR_TITLE)" == "2 commits ahead of main" ]] || fail "$host: CR_TITLE=$(key "$out" CR_TITLE)"
  [[ "$(key "$out" IS_OWN_CR)" == 1 && "$(key "$out" OPEN_THREADS)" == 0 ]] || fail "$host: own, no threads: $out"
  [[ "$(key "$out" CR_HEAD_SHA)" == "$second" && "$(key "$out" CR_BASE_SHA)" == "$base" ]] || fail "$host: the range is the branch's commits: $out"
  grep -q '^## Add a$' "$(key "$out" DESC_PATH)" || fail "$host: DESC_PATH holds the subjects: $(cat "$(key "$out" DESC_PATH)")"
  grep -q '^Because a\.$' "$(key "$out" DESC_PATH)" || fail "$host: DESC_PATH holds the bodies: $(cat "$(key "$out" DESC_PATH)")"
  [[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 2 ]] || fail "$host: nothing recorded -> 2 unreviewed: $out"

  rec=$(bash "$review_status_sh" record --local --base "$base" --head "$first" --result approved --note "kept a" --repo "$repo")
  [[ "$(key "$rec" STATUS_RECORDED)" == 1 && "$(key "$rec" STATUS_UNREVIEWED)" == 1 ]] || fail "$host: record --local: $rec"
  [[ -s "$repo/.git/anchor/review-status.json" ]] || fail "$host: the local record is in the git directory"
  [[ "$(jq -r '.[0].by[0]' "$(key "$rec" STATUS_ROWS_PATH)")" == reviewer ]] || fail "$host: the round is by the signed-in user"

  out=$(bash "$review_cr_sh" --repo "$repo")
  [[ "$(key "$out" REVIEW_STATUS_UNREVIEWED)" == 1 && "$(key "$out" REVIEW_STATUS_OLDEST)" == "$second" ]] \
    || fail "$host: the recorded commit is skipped: $out"
  [[ "$(jq -c . "$(key "$out" REVIEW_DECISIONS_PATH)")" == '["kept a"]' ]] || fail "$host: the local decisions are read"

  git -C "$repo" checkout --quiet main
  set +e
  out=$(bash "$review_cr_sh" --repo "$repo" 2>/dev/null); rc=$?
  set -e
  [[ $rc -ne 0 && "$(key "$out" REVIEW_ERROR)" == *"default branch"* ]] || fail "$host: the default branch is nothing to review: $out"
done
ok "a branch with no CR reviews its own commits and skips those the local record covers"

# A branch with no CR, stacked on another branch's open CR: the predecessor's
# commits are that CR's to review, so the range starts at its branch.
export CR_LIST="$work/cr-list.json"
for host in github.com gitlab.com; do
  read -r srepo _ _ <<<"$(make_repo "$host" "stacked-$host" pull 7)"
  : > "$CR_JSON"
  git -C "$srepo" checkout --quiet -b pred
  pred=$(add_commit "$srepo" p)
  git -C "$srepo" push --quiet -u origin pred
  git -C "$srepo" checkout --quiet -b stacked
  top=$(add_commit "$srepo" s)
  if [[ "$host" == github.com ]]; then
    printf '[{"headRefName":"pred","headRefOid":"%s","number":9,"url":"u","baseRefName":"main"}]\n' "$pred" > "$CR_LIST"
  else
    printf '[{"source_branch":"pred","sha":"%s","iid":9,"web_url":"u","target_branch":"main"}]\n' "$pred" > "$CR_LIST"
  fi
  out=$(bash "$review_cr_sh" --repo "$srepo")
  [[ "$(key "$out" BASE_BRANCH)" == pred && "$(key "$out" CR_TITLE)" == "1 commit ahead of pred" ]] \
    || fail "$host: a stacked branch is reviewed from its predecessor's branch: $out"
  [[ "$(key "$out" CR_BASE_SHA)" == "$pred" && "$(key "$out" CR_HEAD_SHA)" == "$top" ]] \
    || fail "$host: the range is the stacked branch's own commit: $out"
  rec=$(bash "$review_status_sh" record --local --base "$pred" --head "$top" --result approved --repo "$srepo")
  [[ "$(key "$rec" STATUS_BASE_BRANCH)" == pred && "$(key "$rec" STATUS_UNREVIEWED)" == 0 ]] \
    || fail "$host: the local record counts from the predecessor's branch, so the one commit is all there is: $rec"
  [[ "$(jq length "$(key "$rec" STATUS_ROWS_PATH)")" == 1 ]] \
    || fail "$host: the rows hold only the stacked branch's commit: $(cat "$(key "$rec" STATUS_ROWS_PATH)")"
done
: > "$CR_LIST"
ok "a branch with no CR stacked on an open CR is reviewed and recorded from that CR's branch"

# Another branch's commits in the same record don't count toward this one.
git -C "$repo" checkout --quiet -b other-work
add_commit "$repo" c >/dev/null
out=$(bash "$review_cr_sh" --repo "$repo")
[[ "$(key "$out" REVIEW_STATUS_COMMITS)" == 1 && "$(jq -c . "$(key "$out" REVIEW_DECISIONS_PATH)")" == '[]' ]] \
  || fail "another branch reads only its own commits from the record: $out"
ok "the local record is read for the branch's own commits"

# The branch's CR, once there is one, is what a review reads.
gl_cr_json "$(git -C "$repo" rev-parse HEAD)" "$base" reviewer opened true
git -C "$repo" push --quiet origin "HEAD:refs/merge-requests/7/head"
out=$(bash "$review_cr_sh" --repo "$repo")
[[ "$(key "$out" HAS_CR)" == 1 && "$(key "$out" CR_IID)" == 7 ]] || fail "a branch with a CR resolves the CR: $out"
ok "a branch with a CR reviews the CR"

echo "# all checks passed"
