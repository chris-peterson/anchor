#!/usr/bin/env bash
# The forge CLI contract: does the gh / glab on PATH still answer the way
# anchor's scripts read it?
#
# anchor's scripts are tested against stub CLIs, so a suite passes whatever a
# new gh or glab does. The real CLI changes under a user without notice: gh
# 2.108.0 began following `gh pr view` with a `gh event listen` hint, and every
# session that ran /anchor:review stopped on a jq parse error, each one going on
# in its own way. This check runs the reads anchor makes against real, stable
# forge items, and fails on the first sign the answer changed:
#
#   - a read that exits non-zero, or whose stdout isn't the JSON anchor parses,
#     or lacks a field a script reads (gh also refuses a `--json` field it no
#     longer knows, so each read passes the exact field list a script asks for)
#   - a flag anchor passes to a write it can't exercise, missing from --help
#   - anchor's own CR resolver, review-cr.sh, failing against the real CLI
#
# What a CLI writes to stderr on success is reported as a note and doesn't
# fail: scripts read through anchor_forge, which drops it (FORGE-16). A new
# notice is still worth knowing about, so CI surfaces each one.
#
# It is not a suite: it needs the network and real forge items, so it is named
# outside tests/run-all.sh's `*.test.sh` and runs daily against the latest
# releases in .github/workflows/check-forge-cli-contract.yml (FORGE-17). Run it
# locally to check the CLIs you have installed:
#
#   bash tests/check-forge-cli-contract.sh            # both forges
#   bash tests/check-forge-cli-contract.sh gitlab     # one
#
# gh needs to be signed in (GH_TOKEN in CI). glab reads the public GitLab
# project anonymously; a GITLAB_TOKEN with read_api reaches the few reads
# gitlab.com refuses without one, and without it those checks print `skip`
# naming the token, rather than passing.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/.."

# --- Fixtures: stable, public, finished items whose shape won't move ---------
# A merged PR, its branch, and a closed issue in anchor itself.
GH_REPO="${ANCHOR_CONTRACT_GH_REPO:-chris-peterson/anchor}"
GH_PR="${ANCHOR_CONTRACT_GH_PR:-236}"
GH_ISSUE="${ANCHOR_CONTRACT_GH_ISSUE:-179}"
GH_BRANCH="${ANCHOR_CONTRACT_GH_BRANCH:-review-pane-rich-label-tab}"
GH_TAG="${ANCHOR_CONTRACT_GH_TAG:-v2.3.1}"
# Most of what anchor reads is an open CR, and a CLI may answer one differently
# from a finished one: gh 2.108.0's hint follows only an open PR. Each CLI's own
# project always has open CRs, so the most recent one is the open fixture.
GH_OPEN_REPO="${ANCHOR_CONTRACT_GH_OPEN_REPO:-cli/cli}"
# glab's own project on gitlab.com: a merged MR anyone can read, and its open ones.
# An epic is a group's, so GL_EPIC is <group>&<iid>.
GL_HOST="${ANCHOR_CONTRACT_GL_HOST:-gitlab.com}"
GL_PROJECT="${ANCHOR_CONTRACT_GL_PROJECT:-gitlab-org/cli}"
GL_EPIC="${ANCHOR_CONTRACT_GL_EPIC:-gitlab-org&1}"
GL_MR="${ANCHOR_CONTRACT_GL_MR:-4798}"
GL_BRANCH="${ANCHOR_CONTRACT_GL_BRANCH:-renovate/gitlab.com-gitlab-org-protos-gen-go-gitlab-autoflow-0.x}"

forges=("$@")
((${#forges[@]})) || forges=(github gitlab)

passed=0 failed=0 skipped=0 noted=0
in_ci() { [[ "${GITHUB_ACTIONS:-}" == true ]]; }
pass() { echo "ok    $1"; passed=$((passed + 1)); }
fail() {
  echo "FAIL  $1: $2"
  in_ci && echo "::error title=forge CLI contract: $1::$2"
  failed=$((failed + 1))
}
skip() { echo "skip  $1: $2"; skipped=$((skipped + 1)); }
note() {
  echo "note  $1 wrote to stderr on success: $2"
  in_ci && echo "::notice title=forge CLI contract: $1 wrote to stderr::$2"
  noted=$((noted + 1))
}

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-check-forge-cli-contract.XXXXXX")"
trap 'rm -rf "$work"' EXIT
err="$work/stderr"

# A checkout-shaped directory whose origin names the fixture project, so the
# CLIs resolve `{owner}/{repo}` and `:fullpath` the way they do in a user's
# repo, without cloning it. Blobs stay on the server: review-cr.sh fetches only
# the CR's commits.
scratch() {
  local dir="$work/$1"
  git init --quiet "$dir"
  git -C "$dir" remote add origin "$2"
  git -C "$dir" config remote.origin.promisor true
  git -C "$dir" config remote.origin.partialclonefilter blob:none
  printf '%s\n' "$dir"
}

# json <label> <jq assertion> <cmd...>: the read succeeds, and its stdout
# alone is JSON satisfying the assertion.
json() {
  local label=$1 assert=$2 out rc=0
  shift 2
  out=$("$@" 2>"$err") || rc=$?
  if ((rc != 0)); then
    fail "$label" "exit $rc: $(head -c 300 "$err" | tr '\n' ' ')"
    return 1
  fi
  if ! jq -e . <<<"$out" >/dev/null 2>&1; then
    fail "$label" "stdout is not JSON: $(head -c 200 <<<"$out" | tr '\n' ' ')"
    return 1
  fi
  if ! jq -e "$assert" <<<"$out" >/dev/null 2>&1; then
    fail "$label" "the answer no longer satisfies $assert"
    return 1
  fi
  [[ ! -s "$err" ]] || note "$label" "$(head -c 200 "$err" | tr '\n' ' ')"
  pass "$label"
  printf '%s\n' "$out" > "$work/last.json"
}

# fields <label> <field,list> <cmd...>: a gh --json read; every field asked for
# is in the answer.
fields() {
  local label=$1 list=$2
  shift 2
  json "$label" "$(jq -rn --arg l "$list" '$l | split(",") | map("has(\"\(.)\")") | join(" and ")') " "$@" --json "$list"
}

# text <label> <regex> <cmd...>: a read whose stdout is one line matching regex.
text() {
  local label=$1 re=$2 out rc=0
  shift 2
  out=$("$@" 2>"$err") || rc=$?
  if ((rc != 0)); then fail "$label" "exit $rc: $(head -c 300 "$err" | tr '\n' ' ')"; return 1; fi
  if [[ ! "$out" =~ $re ]]; then fail "$label" "stdout no longer matches $re: $(head -c 200 <<<"$out" | tr '\n' ' ')"; return 1; fi
  [[ ! -s "$err" ]] || note "$label" "$(head -c 200 "$err" | tr '\n' ' ')"
  pass "$label"
}

# flags <cmd...> -- <flag...>: each flag anchor passes is in the command's help.
flags() {
  local cmd=() f help missing=()
  while [[ $1 != -- ]]; do cmd+=("$1"); shift; done
  shift
  help=$("${cmd[@]}" --help 2>&1)
  for f in "$@"; do
    # A flag ends at anything that can't continue its name: gh 2.108.0 writes
    # booleans as `--squash[=true|false]`, older releases as `--squash`.
    grep -qE -- "(^|[[:space:],])$f([^[:alnum:]-]|$)" <<<"$help" || missing+=("$f")
  done
  if ((${#missing[@]})); then
    fail "${cmd[*]} flags" "no longer documents ${missing[*]}"
  else
    pass "${cmd[*]} flags"
  fi
}

# review <label> <dir> <cr>: anchor's CR resolver end to end, against the CLI.
review() {
  local label=$1 dir=$2 cr=$3 out rc=0
  out=$(bash "$root/scripts/review-cr.sh" "$cr" --repo "$dir" 2>"$err") || rc=$?
  if ((rc != 0)) || ! grep -q "^CR_IID=$cr$" <<<"$out"; then
    fail "$label" "exit $rc: $(grep -m1 '^REVIEW_ERROR=' <<<"$out" || head -c 300 "$err" | tr '\n' ' ')"
    return 1
  fi
  pass "$label"
}

# The reads anchor makes of one PR, in a checkout of <repo>, labelled <which>.
gh_cr_reads() {
  local repo=$1 pr=$2 which=$3
  fields "gh pr view (review-cr, $which)"       number,url,title,author,isDraft,state,headRefOid,baseRefOid,body gh pr view "$pr"
  fields "gh pr view (merge-gates, $which)"     number,url,title,state,isDraft,headRefOid,headRefName,baseRefName,baseRefOid,author,body,mergeable,mergeStateStatus,reviewDecision,commits,statusCheckRollup gh pr view "$pr"
  fields "gh pr view (merge read-back, $which)" url,title,state,mergedAt,mergeCommit,baseRefName,headRefName gh pr view "$pr"
  fields "gh pr view (mark-ready, $which)"      url,isDraft,number,title,state,headRefOid,headRefName gh pr view "$pr"
  fields "gh pr view (review-status, $which)"   author,body,baseRefOid,headRefOid,isDraft,url gh pr view "$pr"
  text   "gh api --jq (review-post, $which)"    '^[0-9a-f]{40}$' gh api "repos/$repo/pulls/$pr" --jq .head.sha
  # GraphQL variables, not shell ones: the single quotes are deliberate.
  # shellcheck disable=SC2016
  json   "gh api graphql (review threads, $which)" '.data.repository.pullRequest.reviewThreads.nodes | type == "array"' \
    gh api graphql -F owner="${repo%%/*}" -F repo="${repo#*/}" -F pr="$pr" -f query='
      query($owner:String!,$repo:String!,$pr:Int!){
        repository(owner:$owner,name:$repo){pullRequest(number:$pr){
          reviewThreads(first:100){nodes{id isResolved path line
            comments(first:100){nodes{author{login __typename} body}}}}}}}'
}

github() {
  local dir sha run open=""
  echo "# gh: $(gh --version | head -1)"
  if ! gh auth status >/dev/null 2>&1; then
    fail "gh auth" "gh is not signed in; set GH_TOKEN"
    return
  fi
  dir=$(scratch github "https://github.com/$GH_REPO.git")
  cd "$dir" || return

  # Actions' own token is an app installation's, which /user refuses; anchor
  # reads the signed-in login there, so a personal token is what covers it.
  if grep -q 'Resource not accessible by integration' <<<"$(gh api user 2>&1)"; then
    skip "gh api user" "the Actions token can't read /user; a personal token as GH_TOKEN covers it"
  else
    json "gh api user"                   '.login | type == "string"'              gh api user
  fi
  gh_cr_reads "$GH_REPO" "$GH_PR" merged
  json   "gh pr list --head"             'type == "array" and length == 1 and .[0].number'                gh pr list --head "$GH_BRANCH" --state all --limit 1 --json number
  json   "gh pr list (stack)"            'type == "array"'                        gh pr list --state open --limit 100 --json headRefName,headRefOid,number,url,baseRefName,isDraft,author
  json   "gh pr list (backlog)"          'type == "array" and length > 0 and (.[0] | has("closingIssuesReferences") and has("updatedAt"))' \
                                                                                  gh pr list --state merged --limit 5 --json number,title,url,body,headRefName,headRefOid,isDraft,author,updatedAt,closingIssuesReferences
  json   "gh issue list (backlog)"       'type == "array"'                        gh issue list --state all --limit 5 --json number,title,url,state,updatedAt,milestone,assignees,body,issueType,parent,subIssuesSummary
  json   "gh issue view (issue)"         '.title and has("body") and has("labels") and has("milestone") and has("issueType")' \
                                                                                  gh issue view "$GH_ISSUE" --json title,body,labels,milestone,issueType
  # shellcheck disable=SC2016  # $owner and $name are GraphQL variables
  json   "gh api graphql issueTypes (issue)" '.data.repository | has("issueTypes")' \
                                                                                  gh api graphql -F "owner=${GH_REPO%%/*}" -F "name=${GH_REPO#*/}" -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){issueTypes(first:50){nodes{name}}}}'
  json   "gh repo view (merge-gates)"    'has("mergeCommitAllowed") and has("squashMergeAllowed") and has("rebaseMergeAllowed")' \
                                                                                  gh repo view --json mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed
  json   "gh repo view (prepare-review)" 'has("deleteBranchOnMerge")'             gh repo view --json deleteBranchOnMerge
  json   "gh api branches (backlog)"     'type == "array" and (.[0] | has("name"))' gh api "repos/$GH_REPO/branches?per_page=5"
  sha=$(gh api "repos/$GH_REPO/pulls/$GH_PR" --jq .head.sha 2>/dev/null)
  if json "gh api actions/runs (pipeline-status)" '.workflow_runs | type == "array" and length > 0' \
       gh api "repos/$GH_REPO/actions/runs?head_sha=$sha&per_page=100"; then
    run=$(jq -r '.workflow_runs[0].id' "$work/last.json")
    json "gh api actions/runs/<id>"      '.status and has("conclusion")'          gh api "repos/$GH_REPO/actions/runs/$run"
    json "gh run view --json jobs"       '.jobs | type == "array"'                gh run view "$run" --json jobs
  fi
  json   "gh release view --json url"    '.url | type == "string"'               gh release view "$GH_TAG" --json url

  flags gh pr create   -- --draft --assignee --base --title --body-file
  flags gh pr edit     -- --body-file --base --add-reviewer --add-label --milestone --title
  flags gh pr merge    -- --delete-branch --match-head-commit --squash --merge --rebase
  flags gh pr ready    -- --undo
  flags gh pr comment  -- --body-file
  flags gh issue create -- --title --body-file --assignee --label --milestone --type --parent
  flags gh issue edit  -- --title --body-file
  flags gh release create -- --title --notes-file --target
  flags gh workflow run -- --ref -f
  flags gh api         -- --jq --paginate --method -X -f -F --hostname --input

  # An attached image needs gh 2.99.0's --attach; older gh is reported by the
  # script, so its absence here is the contract changing.
  flags gh pr create   -- --attach

  text "gh auth status (resolve-target)" 'Logged in to' bash -c 'gh auth status 2>&1'

  dir=$(scratch github-open "https://github.com/$GH_OPEN_REPO.git")
  cd "$dir" || return
  if json "gh pr list --state open ($GH_OPEN_REPO)" 'type == "array" and length > 0 and .[0].number' \
       gh pr list --state open --limit 1 --json number; then
    open=$(jq -r '.[0].number' "$work/last.json")
    gh_cr_reads "$GH_OPEN_REPO" "$open" "open $GH_OPEN_REPO#$open"
  fi

  cd "$root" || return
  review "review-cr.sh on a merged GitHub PR" "$(scratch github-review "https://github.com/$GH_REPO.git")" "$GH_PR"
  [[ -z "$open" ]] \
    || review "review-cr.sh on an open GitHub PR" "$(scratch github-open-review "https://github.com/$GH_OPEN_REPO.git")" "$open"
}

gitlab() {
  local dir authed=0 open=""
  echo "# glab: $(glab --version | head -1)"
  [[ -n "${GITLAB_TOKEN:-}" ]] && authed=1
  dir=$(scratch gitlab "https://$GL_HOST/$GL_PROJECT.git")
  cd "$dir" || return

  json "glab api projects/:fullpath"     '.id and .path_with_namespace'           glab api "projects/:fullpath"
  json "glab mr view --output json"      '.iid and .web_url and .diff_refs.head_sha and .diff_refs.base_sha and .diff_refs.start_sha and has("draft") and .author.username and .state and has("description") and .sha and .source_branch and .target_branch' \
                                                                                  glab mr view "$GL_MR" --output json
  if json "glab mr list (open)"          'type == "array" and length > 0 and .[0].iid' glab mr list --output json --per-page 1; then
    open=$(jq -r '.[0].iid' "$work/last.json")
    json "glab mr view --output json (open !$open)" '.iid and .web_url and .diff_refs.head_sha and .diff_refs.base_sha and .diff_refs.start_sha and has("draft") and .author.username and .state == "opened" and has("description") and .sha' \
                                                                                  glab mr view "$open" --output json
  fi
  json "glab mr list --source-branch --all" 'type == "array" and length > 0 and .[0].iid' \
                                                                                  glab mr list --source-branch "$GL_BRANCH" --all --output json
  json "glab mr list (stack)"            'type == "array" and (length == 0 or (.[0] | .iid and .source_branch and .sha and .web_url and .target_branch and has("draft") and .author.username))' \
                                                                                  glab mr list --output json --per-page 100
  json "glab mr list --merged (backlog)" 'type == "array" and length > 0'         glab mr list --merged --output json --per-page 5
  json "glab issue list (backlog)"       'type == "array"'                        glab issue list --output json --per-page 5
  json "glab api groups/<group>/epics/<iid> (issue)" '.iid and .title and has("description") and (.labels | type == "array") and .web_url' \
                                                                                  glab api "groups/$(jq -rn --arg g "${GL_EPIC%&*}" '$g | @uri')/epics/${GL_EPIC##*&}"
  json "glab api graphql epics (backlog)" '(has("errors") | not) and (.data.group.workItems.nodes[0] | .iid and .webUrl and .state and .updatedAt and .namespace.fullPath and ([.widgets[] | keys[]] | contains(["dueDate", "milestone", "rolledUpCountsByType"])))' \
                                                                                  glab api graphql -f query="{ group(fullPath: \"${GL_EPIC%&*}\") { workItems(types: [EPIC], state: all, includeAncestors: true, first: 1, iids: [\"${GL_EPIC##*&}\"]) { nodes { iid webUrl state updatedAt namespace { fullPath } widgets(onlyTypes: [START_AND_DUE_DATE, MILESTONE, HIERARCHY]) { ... on WorkItemWidgetStartAndDueDate { dueDate } ... on WorkItemWidgetMilestone { milestone { dueDate } } ... on WorkItemWidgetHierarchy { rolledUpCountsByType { countsByState { all closed } } } } } } } }"
  json "glab api merge_requests/<iid>"   '.iid and .diff_refs.head_sha and .id'   glab api "projects/:fullpath/merge_requests/$GL_MR"
  json "glab api approvals"              'has("approved_by")'                     glab api "projects/:fullpath/merge_requests/$GL_MR/approvals"
  json "glab api --paginate commits"     'type == "array" and length > 0'         glab api --paginate "projects/:fullpath/merge_requests/$GL_MR/commits?per_page=100"
  json "glab api blocks (cr-dependency)" 'type == "array"'                        glab api "projects/:fullpath/merge_requests/$GL_MR/blocks"
  json "glab api branches (backlog)"     'type == "array"'                        glab api "projects/:fullpath/repository/branches?per_page=5"
  if json "glab api pipelines"           'type == "array" and length > 0'         glab api "projects/:fullpath/pipelines?per_page=1"; then
    json "glab api pipelines/<id>/jobs"  'type == "array"'                        glab api "projects/:fullpath/pipelines/$(jq -r '.[0].id' "$work/last.json")/jobs?per_page=100"
  fi
  json "glab release view -F json"       '.tag_name and ._links.self'             glab release view "$(glab api "projects/:fullpath/releases?per_page=1" 2>/dev/null | jq -r '.[0].tag_name')" -F json

  if ((authed)); then
    json "glab api user"                 '.username | type == "string"'           glab api user
    json "glab api --paginate discussions" 'type == "array"'                      glab api --paginate "projects/:fullpath/merge_requests/$GL_MR/discussions?per_page=100"
    json "glab api milestones"           'type == "array"'                        glab api "projects/:fullpath/milestones?per_page=5"
  else
    for c in "glab api user" "glab api --paginate discussions" "glab api milestones"; do
      skip "$c" "$GL_HOST answers it only with a token; set GITLAB_TOKEN (read_api)"
    done
  fi

  flags glab mr create   -- --draft --yes --title --description --target-branch --remove-source-branch --assignee
  flags glab mr update   -- --ready --draft --target-branch --reviewer --assignee --description --label --milestone --remove-source-branch
  flags glab mr merge    -- --remove-source-branch --sha --yes --auto-merge --squash
  flags glab mr view     -- --output
  flags glab mr list     -- --output --per-page --source-branch --all --merged
  flags glab issue create -- --title --description --label --milestone
  flags glab issue update -- --assignee --label --unlabel --milestone
  flags glab release create -- --name --ref --notes-file
  flags glab release view -- -F
  flags glab api         -- --paginate --method -X -F --hostname --input
  flags glab ci run      -- --variables

  cd "$root" || return
  # review-cr.sh reads the MR's discussions, which gitlab.com answers only with
  # a token.
  if ((authed)); then
    review "review-cr.sh on a GitLab MR" "$(scratch gitlab-review "https://$GL_HOST/$GL_PROJECT.git")" "$GL_MR"
  else
    skip "review-cr.sh on a GitLab MR" "$GL_HOST answers its discussions read only with a token; set GITLAB_TOKEN (read_api)"
  fi
}

for f in "${forges[@]}"; do
  case "$f" in
    github | gitlab) "$f" ;;
    *) echo "usage: check-forge-cli-contract.sh [github] [gitlab]" >&2; exit 64 ;;
  esac
done

echo "# $passed passed, $failed failed, $skipped skipped, $noted noted"
((failed == 0))
