#!/usr/bin/env bash
# Functional test for scripts/stack.sh.
#
# Drives the real script against a local bare remote holding a real stack of
# branches, with stub `gh` / `glab` serving the open-CR listing, the per-MR
# details GitLab's listing lacks, and the retarget call. The remote path embeds
# `github.com` / `gitlab.com` because forge detection matches on the origin URL.
#
# The stack: main <- a (#1) <- b (#2) <- c (#3), where #3 targets main though c
# was cut from b, which is the CR `show` has to draw under #2 and flag. #9 is
# someone else's, on main, and shows only with --all.
set -euo pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stack_sh="$here/../scripts/stack.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

if ! command -v jq >/dev/null 2>&1; then
  echo "# jq is not on PATH; skipping"
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-stack-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

bin="$work/bin"
mkdir -p "$bin"

cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-} ${2:-}" in
  "pr list") cat "$CR_LIST" ;;
  "pr view") f="$VIEW_DIR/$3.json"; [[ -s "$f" ]] || exit 1; cat "$f" ;;
  "pr edit") [[ "${EDIT_FAIL:-0}" == 1 ]] && { echo "HTTP 401: Bad credentials" >&2; exit 1; }
             echo "pr edit $3 $4 $5" >> "$EDIT_LOG" ;;
  "api user") printf '{"login":"%s"}\n' "$VIEWER_LOGIN" ;;
  "api graphql")
    if [[ "$(cat "$STACK_JSON")" == unsupported ]]; then
      echo "gh: Field 'stack' doesn't exist on type 'PullRequest'" >&2; exit 1
    fi
    cat "$STACK_JSON" ;;
  "stack --version") [[ "$GH_STACK" == 1 ]] || { echo "unknown command \"stack\" for \"gh\"" >&2; exit 1; }
                     echo "gh stack version 0.1.0" ;;
  "stack link") shift 2; echo "stack link $*" >> "$EDIT_LOG"; cp "$STACK_LINKED" "$STACK_JSON" ;;
  *) echo "stub gh: unhandled command: $*" >&2; exit 1 ;;
esac
EOF
cat > "$bin/glab" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-} ${2:-}" in
  "mr list") cat "$CR_LIST" ;;
  "mr view") f="$VIEW_DIR/$3.json"; [[ -s "$f" ]] || exit 1; cat "$f" ;;
  "mr update") echo "mr update $3 $4 $5" >> "$EDIT_LOG" ;;
  "api user") printf '{"username":"%s"}\n' "$VIEWER_LOGIN" ;;
  "api projects/:fullpath/merge_requests/"*)
    rest="${2#projects/:fullpath/merge_requests/}"
    case "$rest" in
      */approvals) cat "$MR_DIR/${rest%/approvals}-approvals.json" ;;
      *)           cat "$MR_DIR/$rest.json" ;;
    esac ;;
  *) echo "stub glab: unhandled command: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$bin/gh" "$bin/glab"
export PATH="$bin:$PATH"

export CR_LIST="$work/cr-list.json"
export VIEW_DIR="$work/views"
export MR_DIR="$work/mrs"
export EDIT_LOG="$work/edits.log"
export VIEWER_LOGIN=me
export EDIT_FAIL=0
export STACK_JSON="$work/stack.json"
export STACK_LINKED="$work/stack-linked.json"
export GH_STACK=1
echo '{"data":{"repository":{"p1":{"stack":null},"p2":{"stack":null},"p3":{"stack":null}}}}' > "$STACK_JSON"
echo '{"data":{"repository":{"p1":{"stack":{"number":7}},"p2":{"stack":{"number":7}},"p3":{"stack":{"number":7}}}}}' > "$STACK_LINKED"
mkdir -p "$VIEW_DIR" "$MR_DIR"

key() { sed -n "s/^$2=//p" <<<"$1"; }

run() {
  rc=0
  out="$(bash "$stack_sh" "$@" 2>&1)" || rc=$?
}

identity() {
  git -C "$1" config user.email "test@example.com"
  git -C "$1" config user.name "Test"
  git -C "$1" config commit.gpgsign false
}

commit_file() {
  printf '%s\n' "$2" > "$1/$2"
  git -C "$1" add -A
  git -C "$1" commit --quiet -m "Change $2"
}

# make_repo <host>: main <- a <- b <- c, and z on main, every branch pushed.
make_repo() {
  local host=$1 remote repo
  remote="$work/remotes/$host/example/repo.git"
  repo="$work/repos/$host"
  mkdir -p "$(dirname "$remote")" "$(dirname "$repo")"
  git init --quiet --bare -b main "$remote"
  git init --quiet -b main "$repo"
  identity "$repo"
  commit_file "$repo" seed.txt
  git -C "$repo" remote add origin "$remote"
  git -C "$repo" push --quiet -u origin main
  git -C "$repo" remote set-head origin main
  local prev=main br
  for br in a b c; do
    git -C "$repo" checkout --quiet -b "$br" "$prev"
    commit_file "$repo" "$br.txt"
    git -C "$repo" push --quiet -u origin "$br"
    prev=$br
  done
  git -C "$repo" checkout --quiet -b z main
  commit_file "$repo" z.txt
  git -C "$repo" push --quiet -u origin z
  git -C "$repo" checkout --quiet c
  echo "$repo"
}

sha() { git -C "$repo" rev-parse "$1"; }

# gh_cr <num> <head> <target> <draft> <author> <review> <merge> <checks>
gh_cr() {
  jq -cn --argjson n "$1" --arg h "$2" --arg t "$3" --argjson d "$4" --arg a "$5" \
    --arg r "$6" --arg m "$7" --arg c "$8" --arg s "$(sha "$2")" '{
      number: $n, title: ("Change " + $h), url: ("https://github.com/example/repo/pull/" + ($n | tostring)),
      headRefName: $h, headRefOid: $s, baseRefName: $t, isDraft: $d, author: {login: $a},
      reviewDecision: $r, mergeStateStatus: $m,
      statusCheckRollup: (if $c == "" then [] else [{status: "COMPLETED", conclusion: $c}] end)}'
}

gl_cr() {
  jq -cn --argjson n "$1" --arg h "$2" --arg t "$3" --argjson d "$4" --arg a "$5" --arg m "$6" --arg s "$(sha "$2")" '{
      iid: $n, title: ("Change " + $h), web_url: ("https://gitlab.com/example/repo/-/merge_requests/" + ($n | tostring)),
      source_branch: $h, sha: $s, target_branch: $t, draft: $d, author: {username: $a},
      detailed_merge_status: $m}'
}

# --- GitHub: show -------------------------------------------------------------------
repo=$(make_repo github.com)
{
  gh_cr 1 a main false me APPROVED CLEAN SUCCESS
  gh_cr 2 b a true me REVIEW_REQUIRED DRAFT ""
  gh_cr 3 c main true me "" DRAFT FAILURE
  gh_cr 9 z main false ana APPROVED CLEAN SUCCESS
} | jq -s . > "$CR_LIST"

run show --repo "$repo"
[[ $rc -eq 0 ]] || fail "show: exit $rc"$'\n'"$out"
tree=$(key "$out" TREE)
expected='#1 Change a ← mergeable now
└ #2 Change b (draft)
  └ #3 Change c (draft) · checks failing ⚠ targets main, stacked on #2 ← current branch'
[[ "$tree" == "$expected" ]] || fail "show: tree"$'\n'"got:"$'\n'"$tree"$'\n'"want:"$'\n'"$expected"
[[ "$(key "$out" STACK_ORDER)" == "#1,#2,#3" ]] || fail "show: STACK_ORDER"$'\n'"$out"
[[ "$(key "$out" STACK_TREES)" == 1 ]] || fail "show: someone else's tree is hidden"
grep -qx 'STACK_CR=2 #3 c main draft failed none waits me stacked-on:b Change c' <<<"$out" \
  || fail "show: STACK_CR for the mis-targeted CR"$'\n'"$out"
grep -qx 'STACK_CR=0 #1 a main ready passed approved now me - Change a' <<<"$out" \
  || fail "show: STACK_CR for the root"$'\n'"$out"
ok "show draws the stack bottom to top, under the branch each CR sits on"

run show --all --repo "$repo"
[[ "$(key "$out" STACK_TREES)" == 2 ]] || fail "show --all: trees"$'\n'"$out"
[[ "$(key "$out" TREE | sed -n 1p)" == "#1 Change a ← mergeable now" ]] || fail "show --all: current tree first"
key "$out" TREE | sed -n 4,5p | grep -qx '#9 Change z ← mergeable now' || fail "show --all: other tree after a blank line"$'\n'"$out"
ok "show --all adds the stacks of others, after the current one"

{
  gh_cr 2 b a false me REVIEW_REQUIRED BLOCKED SUCCESS
  gh_cr 3 c b false me CHANGES_REQUESTED BLOCKED ""
} | jq -s . > "$CR_LIST"
run show --repo "$repo"
expected='#2 Change b ⚠ base a has no open CR
└ #3 Change c · changes requested ← current branch'
[[ "$(key "$out" TREE)" == "$expected" ]] || fail "show: merged base"$'\n'"$out"
grep -q '^STACK_CR=0 #2 b a ready passed required blocked me base-not-open' <<<"$out" || fail "show: base-not-open flag"$'\n'"$out"
ok "a CR whose base has no open CR is flagged at the root"

# --- GitHub: new -----------------------------------------------------------------
echo '{"url":"https://github.com/example/repo/pull/3","number":3,"state":"OPEN"}' > "$VIEW_DIR/c.json"
run new d --repo "$repo"
[[ $rc -eq 0 ]] || fail "new: exit $rc"$'\n'"$out"
[[ "$(key "$out" NEW_BRANCH)" == d && "$(key "$out" BASE_BRANCH)" == c && "$(key "$out" STACKED)" == 1 ]] \
  || fail "new: keys"$'\n'"$out"
[[ "$(key "$out" BASE_CR_REF)" == "#3" && "$(key "$out" BASE_PUSHED)" == 1 ]] || fail "new: base CR"$'\n'"$out"
[[ "$(git -C "$repo" symbolic-ref --short HEAD)" == d ]] || fail "new: d is checked out"
[[ "$(sha d)" == "$(sha c)" ]] || fail "new: d starts at c"
run new d --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *exists* ]] || fail "new: an existing branch"$'\n'"$out"
run new 'bad..name' --repo "$repo"
[[ $rc -eq 1 ]] || fail "new: an invalid name"
git -C "$repo" checkout --quiet main
run new e --repo "$repo"
[[ "$(key "$out" STACKED)" == 0 && -z "$(key "$out" BASE_CR_REF)" ]] || fail "new: from the default branch"$'\n'"$out"
[[ "$(key "$out" DEFAULT_FF)" == up-to-date && "$(key "$out" DEFAULT_BEHIND)" == 0 ]] || fail "new: a current default branch"$'\n'"$out"
ok "new cuts the next branch on top of the current one"

# --- new from a default branch that is behind origin's -----------------------------
# A second clone lands commits on origin's main the checkout hasn't fetched. A
# branch cut from the stale main would start on a base review has to rebase.
fresh=$(make_repo fresh.github.com)
pusher="$work/pusher"
git clone --quiet "$(git -C "$fresh" remote get-url origin)" "$pusher" 2>/dev/null
identity "$pusher"
advance_origin() { commit_file "$pusher" "$1"; git -C "$pusher" push --quiet origin main; }
git -C "$fresh" checkout --quiet main
advance_origin up1.txt
advance_origin up2.txt
git -C "$fresh" push --quiet origin --delete z
rc=0; out="$(bash "$stack_sh" new f --repo "$fresh" 2>&1)" || rc=$?
[[ $rc -eq 0 && "$(key "$out" STACKED)" == 0 ]] || fail "new behind: exit $rc"$'\n'"$out"
[[ "$(key "$out" DEFAULT_FF)" == fast-forwarded && "$(key "$out" DEFAULT_BEHIND)" == 2 ]] \
  || fail "new behind: catch-up keys"$'\n'"$out"
[[ "$(git -C "$fresh" rev-parse f)" == "$(git -C "$pusher" rev-parse main)" ]] || fail "new behind: f starts at origin's tip"
[[ "$(git -C "$fresh" rev-parse main)" == "$(git -C "$pusher" rev-parse main)" ]] || fail "new behind: main fast-forwarded"
git -C "$fresh" rev-parse --verify --quiet refs/remotes/origin/z >/dev/null && fail "new behind: the fetch didn't prune"
git -C "$fresh" rev-parse --abbrev-ref 'f@{u}' >/dev/null 2>&1 && fail "new behind: f tracks origin/main"
ok "new from a stale default branch fetches with --prune, fast-forwards it, and cuts at origin's tip"

# --from-default, from another branch: main is caught up without being checked out.
git -C "$fresh" checkout --quiet a
advance_origin up3.txt
rc=0; out="$(bash "$stack_sh" new g --from-default --repo "$fresh" 2>&1)" || rc=$?
[[ $rc -eq 0 && "$(key "$out" BASE_BRANCH)" == main && "$(key "$out" STACKED)" == 0 ]] || fail "new --from-default: exit $rc"$'\n'"$out"
[[ "$(key "$out" DEFAULT_FF)" == fast-forwarded && "$(key "$out" DEFAULT_BEHIND)" == 1 ]] || fail "new --from-default: keys"$'\n'"$out"
[[ "$(git -C "$fresh" rev-parse g)" == "$(git -C "$pusher" rev-parse main)" ]] || fail "new --from-default: g starts at origin's tip"
[[ "$(git -C "$fresh" rev-parse main)" == "$(git -C "$pusher" rev-parse main)" ]] || fail "new --from-default: main fast-forwarded"
ok "new --from-default cuts from origin's default branch while another branch is checked out"

# Uncommitted changes the catch-up would overwrite: refused, nothing cut.
git -C "$fresh" checkout --quiet main
advance_origin up4.txt
echo local > "$fresh/up4.txt"
rc=0; out="$(bash "$stack_sh" new h --repo "$fresh" 2>&1)" || rc=$?
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"uncommitted changes"* ]] || fail "new refused: exit $rc"$'\n'"$out"
[[ "$(git -C "$fresh" symbolic-ref --short HEAD)" == main ]] || fail "new refused: still on main"
git -C "$fresh" rev-parse --verify --quiet refs/heads/h >/dev/null && fail "new refused: h was cut"
rm "$fresh/up4.txt"
ok "new stops when catching up would overwrite uncommitted changes"

# A default branch with commits origin lacks: cut from it, and say so.
commit_file "$fresh" mine.txt
rc=0; out="$(bash "$stack_sh" new i --repo "$fresh" 2>&1)" || rc=$?
[[ $rc -eq 0 && "$(key "$out" DEFAULT_FF)" == diverged && "$(key "$out" DEFAULT_BEHIND)" == 1 ]] || fail "new diverged: keys"$'\n'"$out"
[[ "$(git -C "$fresh" rev-parse i)" == "$(git -C "$fresh" rev-parse main)" ]] || fail "new diverged: i carries main's own commit"
ok "new from a diverged default branch cuts at it and reports what origin has"

# origin out of reach: cut from what the checkout last saw, and say the fetch failed.
git -C "$fresh" checkout --quiet a
git -C "$fresh" remote set-url origin "$work/remotes/missing.github.com/repo.git"
rc=0; out="$(bash "$stack_sh" new j --from-default --repo "$fresh" 2>&1)" || rc=$?
[[ $rc -eq 0 && -n "$(key "$out" FETCH_ERROR)" ]] || fail "new offline: exit $rc"$'\n'"$out"
ok "new reports a failed fetch rather than hiding it"

# --- GitHub: retarget ------------------------------------------------------------
git -C "$repo" checkout --quiet c
{
  gh_cr 1 a main false me APPROVED CLEAN SUCCESS
  gh_cr 2 b a true me REVIEW_REQUIRED DRAFT ""
  gh_cr 3 c main true me "" DRAFT ""
  gh_cr 9 z main false ana APPROVED CLEAN SUCCESS
} | jq -s . > "$CR_LIST"
: > "$EDIT_LOG"
run retarget --onto '#2' --repo "$repo"
[[ $rc -eq 0 && "$(key "$out" RETARGET)" == "done" ]] || fail "retarget: exit $rc"$'\n'"$out"
[[ "$(key "$out" PREVIOUS_TARGET)" == main && "$(key "$out" NEW_TARGET)" == b ]] || fail "retarget: targets"$'\n'"$out"
[[ "$(cat "$EDIT_LOG")" == "pr edit 3 --base b" ]] || fail "retarget: the forge call"$'\n'"$(cat "$EDIT_LOG")"
for form in 2 b origin/b https://github.com/example/repo/pull/2; do
  : > "$EDIT_LOG"
  run retarget --onto "$form" --repo "$repo"
  [[ "$(cat "$EDIT_LOG")" == "pr edit 3 --base b" ]] || fail "retarget: --onto $form"$'\n'"$out"
done
ok "retarget points the CR at a branch named by CR number, branch, or URL"

{
  gh_cr 1 a main false me APPROVED CLEAN SUCCESS
  gh_cr 3 c b true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
: > "$EDIT_LOG"
run retarget --onto b --repo "$repo"
[[ "$(key "$out" RETARGET)" == unchanged && ! -s "$EDIT_LOG" ]] || fail "retarget: already there"$'\n'"$out"
run retarget --onto '#7' --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"not an open CR"* ]] || fail "retarget: a closed CR"$'\n'"$out"
run retarget --onto nope --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"no branch"* ]] || fail "retarget: an unknown branch"$'\n'"$out"
git -C "$repo" checkout --quiet a
{
  gh_cr 1 a main false me APPROVED CLEAN SUCCESS
  gh_cr 2 b a false me "" CLEAN ""
  gh_cr 3 c b false me "" CLEAN ""
} | jq -s . > "$CR_LIST"
run retarget --onto c --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *cycle* ]] || fail "retarget: a cycle"$'\n'"$out"
git -C "$repo" checkout --quiet d
run retarget --onto b --repo "$repo"
[[ $rc -eq 0 && "$(key "$out" RETARGET)" == no-cr ]] || fail "retarget: no CR"$'\n'"$out"
ok "retarget refuses a closed CR, an unknown branch, and a cycle, and reports no CR"

git -C "$repo" checkout --quiet z
{
  gh_cr 1 a main false me APPROVED CLEAN SUCCESS
  gh_cr 9 z main false ana APPROVED CLEAN SUCCESS
} | jq -s . > "$CR_LIST"
: > "$EDIT_LOG"
run retarget --onto a --repo "$repo"
[[ $rc -eq 66 && "$(key "$out" CONFIRM_OTHERS)" == "#9:ana" && ! -s "$EDIT_LOG" ]] || fail "retarget: someone else's CR"$'\n'"$out"
run retarget --onto a --allow-others --repo "$repo"
[[ $rc -eq 0 && "$(cat "$EDIT_LOG")" == "pr edit 9 --base a" ]] || fail "retarget: --allow-others"$'\n'"$out"
EDIT_FAIL=1 run retarget --onto a --allow-others --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_AUTH)" == 1 ]] || fail "retarget: an auth failure"$'\n'"$out"
ok "retarget asks before moving someone else's CR, and marks an auth failure"

# --- GitHub: native stacks ----------------------------------------------------------
git -C "$repo" checkout --quiet c
{
  gh_cr 1 a main false me "" DRAFT ""
  gh_cr 2 b a true me "" DRAFT ""
  gh_cr 3 c b true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
unlinked=$(cat "$STACK_JSON")
run show --repo "$repo"
[[ $rc -eq 0 && "$(key "$out" NATIVE_STACK)" == unlinked ]] || fail "show: an unlinked stack"$'\n'"$out"
GH_STACK=0 run show --repo "$repo"
[[ "$(key "$out" NATIVE_STACK)" == no-gh-stack ]] || fail "show: no gh-stack extension"$'\n'"$out"
GH_STACK=0 run link --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"gh extension install github/gh-stack"* ]] \
  || fail "link: no gh-stack extension"$'\n'"$out"
ok "show reports a stack GitHub doesn't hold as one, and whether gh-stack can link it"

: > "$EDIT_LOG"
run link --repo "$repo"
[[ $rc -eq 0 && "$(key "$out" LINK)" == "done" && "$(key "$out" NATIVE_STACK_NUMBER)" == 7 ]] || fail "link: exit $rc"$'\n'"$out"
[[ "$(key "$out" LINK_ORDER)" == "#1,#2,#3" ]] || fail "link: order"$'\n'"$out"
[[ "$(cat "$EDIT_LOG")" == "stack link --base main 1 2 3" ]] || fail "link: the gh-stack call"$'\n'"$(cat "$EDIT_LOG")"
: > "$EDIT_LOG"
run link --repo "$repo"
[[ $rc -eq 0 && "$(key "$out" LINK)" == unchanged && ! -s "$EDIT_LOG" ]] || fail "link: already linked"$'\n'"$out"
run show --repo "$repo"
[[ "$(key "$out" NATIVE_STACK)" == linked && "$(key "$out" NATIVE_STACK_NUMBER)" == 7 ]] || fail "show: a linked stack"$'\n'"$out"
ok "link makes the stack one GitHub stack, bottom to top, and leaves a linked one alone"

echo "$unlinked" > "$STACK_JSON"
{
  gh_cr 1 a main false me "" DRAFT ""
  gh_cr 2 b a true ana "" DRAFT ""
  gh_cr 3 c b true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
: > "$EDIT_LOG"
run link --repo "$repo"
[[ $rc -eq 66 && "$(key "$out" CONFIRM_OTHERS)" == "#2:ana" && ! -s "$EDIT_LOG" ]] || fail "link: someone else's CR"$'\n'"$out"
{
  gh_cr 1 a main false me "" DRAFT ""
  gh_cr 2 b a true me "" DRAFT ""
  gh_cr 3 c main true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
run link --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == "#3 targets"* && ! -s "$EDIT_LOG" ]] || fail "link: a mis-targeted CR"$'\n'"$out"
run show --repo "$repo"
[[ -z "$(key "$out" NATIVE_STACK)" ]] || fail "show: no native state for a mis-targeted stack"$'\n'"$out"
{
  gh_cr 1 a main false me "" DRAFT ""
  gh_cr 2 b a true me "" DRAFT ""
  gh_cr 3 c a true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
run link --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *forks* ]] || fail "link: a forked stack"$'\n'"$out"
echo unsupported > "$STACK_JSON"
{
  gh_cr 1 a main false me "" DRAFT ""
  gh_cr 2 b a true me "" DRAFT ""
  gh_cr 3 c b true me "" DRAFT ""
} | jq -s . > "$CR_LIST"
run show --repo "$repo"
[[ $rc -eq 0 && -z "$(key "$out" NATIVE_STACK)" ]] || fail "show: a host without stacks"$'\n'"$out"
run link --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"no pull request stacks"* ]] || fail "link: a host without stacks"$'\n'"$out"
echo "$unlinked" > "$STACK_JSON"
ok "link asks before taking in someone else's CR, and refuses a mis-targeted or forked stack"

# --- GitLab -----------------------------------------------------------------------
repo=$(make_repo gitlab.com)
{
  gl_cr 1 a main false me need_rebase
  gl_cr 2 b a false me not_approved
  gl_cr 3 c b true me draft_status
} | jq -s . > "$CR_LIST"
echo '{"head_pipeline":{"status":"success"}}' > "$MR_DIR/1.json"
echo '{"approved":true,"approvals_left":0,"approved_by":[{"user":{"username":"ana"}}]}' > "$MR_DIR/1-approvals.json"
echo '{"head_pipeline":{"status":"failed"}}' > "$MR_DIR/2.json"
echo '{"approved":false,"approvals_left":1,"approved_by":[]}' > "$MR_DIR/2-approvals.json"
echo '{"head_pipeline":null}' > "$MR_DIR/3.json"
echo '{"approved":false,"approvals_left":0,"approved_by":[]}' > "$MR_DIR/3-approvals.json"
run show --repo "$repo"
[[ $rc -eq 0 ]] || fail "gitlab show: exit $rc"$'\n'"$out"
expected='!1 Change a · behind its base
└ !2 Change b · checks failing
  └ !3 Change c (draft) ← current branch'
[[ "$(key "$out" TREE)" == "$expected" ]] || fail "gitlab show: tree"$'\n'"$out"
grep -qx 'STACK_CR=0 !1 a main ready passed approved behind me - Change a' <<<"$out" || fail "gitlab show: !1"$'\n'"$out"
grep -qx 'STACK_CR=1 !2 b a ready failed required waits me - Change b' <<<"$out" || fail "gitlab show: !2"$'\n'"$out"
[[ "$(key "$out" STACK_ORDER)" == '!1,!2,!3' ]] || fail "gitlab show: order"
ok "GitLab: each MR's pipeline and approvals come from its own record"

: > "$EDIT_LOG"
run retarget --onto '!1' --repo "$repo"
[[ "$(cat "$EDIT_LOG")" == "mr update 3 --target-branch a" ]] || fail "gitlab retarget"$'\n'"$out"$'\n'"$(cat "$EDIT_LOG")"
ok "GitLab: retarget sets the MR's target branch"

run link --repo "$repo"
[[ $rc -eq 1 && "$(key "$out" STACK_ERROR)" == *"GitHub feature"* ]] || fail "gitlab link"$'\n'"$out"
ok "GitLab: link is refused, since chained targets are the stack there"

run show --bogus
[[ $rc -eq 64 ]] || fail "usage: exit $rc"
run retarget --repo "$repo"
[[ $rc -eq 64 ]] || fail "usage: retarget without --onto"
ok "usage errors exit 64"
