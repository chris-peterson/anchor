#!/usr/bin/env bash
# One-shot pre-flight recon for /anchor:commit: stages the paths it was given,
# then gathers everything Steps 1-3 need to decide the route, and prints it as a
# single KEY=value block so the skill reads one command's output instead of
# running stage + stat + look-ahead + squash-check + branch/default + config as
# separate visible calls. Fewer calls, less to narrate — the review preview comes
# sooner.
#
# Staging is path-scoped (`--path`, repeatable) rather than `git add -A`. A
# checkout can be shared by more than one agent session, and a whole-tree add
# sweeps up whatever the others have in flight — their files then get reviewed
# and committed under this session's message. With no `--path` this stages
# nothing, reports STAGED=0, and counts whatever the index holds as OTHER_STAGED.
#
# It does NOT read the full staged diff: the model needs that verbatim to draft
# the message, so the skill reads `git diff --cached` itself. Tests stay out too,
# and run *after* this block: their output must show, and the runner is
# discovered by the model so it can report progress and act on a failure. This
# runs first because it's cheap and decides whether a suite needs running at all
# — the push-existing and nothing-to-do routes have no commit to test.
#
# --repo <path> retargets onto a checkout other than the cwd repo
# (see scripts/lib/resolve-context.sh).
#
# --path <p> names a path to stage, repeatable, relative to the repo root. A path
# that is already partly staged is refused (exit 67) before anything is staged.
#
# --staged-path <p> names a path whose staged hunks are the commit, repeatable:
# it is never staged, and it must have something staged (exit 65 otherwise).
#
# Output (KEY=value on stdout):
#   REPO_ROOT=<path>        the resolved target checkout, so the skill needs no
#                           separate `git rev-parse --show-toplevel` call
#   STAGED=<0|1>            1 == a named path has something staged
#   OTHER_STAGED=<n>        staged paths this call did not stage — someone else's
#                           in-flight work sharing the checkout, which the skill
#                           surfaces rather than committing
#   RENAME_SOURCES=<n>      the old names of staged renames whose new name was
#                           named: part of this commit, not counted as foreign
#   STAT=<summary>          the `git diff --cached --stat` total line (empty if nothing staged)
#   BRANCH=<name>           current branch (empty on detached HEAD)
#   DEFAULT_BRANCH=<name>   origin/HEAD -> main -> master (empty if none resolve)
#   ON_DEFAULT_BRANCH=<0|1> 1 == BRANCH is the default branch
#   AHEAD=<n>               unpushed commit count; with no upstream, the commits
#                           no origin ref holds (empty when neither exists)
#   UNPUSHED_BASE=<sha>     the commit those unpushed commits start after, so
#                           `UNPUSHED_BASE...HEAD` is what the push sends; empty
#                           when neither exists
#   SQUASH=<allowed|blocked> ... plus SQUASH_FORCE_PUSH / ALLOW_MESSAGE_AMEND /
#                            PRIOR_SUBJECT — emitted verbatim by squash-check.sh
#   ANCHOR_CONFIG=<json>    the anchor.* keys as a JSON object ({} when none)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/resolve-context.sh
source "$here/lib/resolve-context.sh"
# shellcheck source=lib/anchor-config.sh
source "$here/lib/anchor-config.sh"
CTX_REPO=""
paths=()
staged_paths=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)     CTX_REPO="${2:?--repo needs a path}"; shift 2 ;;
    --path)     paths+=("${2:?--path needs a path}"); shift 2 ;;
    --staged-path) staged_paths+=("${2:?--staged-path needs a path}"); shift 2 ;;
    *) echo "commit-preflight.sh: unknown argument: $1" >&2; exit 64 ;;
  esac
done
ctx_resolve_repo

# shellcheck source=lib/stage-paths.sh
source "$here/lib/stage-paths.sh"
anchor_require_staged "commit-preflight.sh" "${staged_paths[@]+"${staged_paths[@]}"}"
anchor_reject_absolute "commit-preflight.sh" "${paths[@]+"${paths[@]}"}"
anchor_refuse_partly_staged "commit-preflight.sh" "${paths[@]+"${paths[@]}"}"
anchor_stage_paths "commit-preflight.sh" "${paths[@]+"${paths[@]}"}"

# The other half of a rename the caller named is theirs, not a peer's.
named=("${paths[@]+"${paths[@]}"}" "${staged_paths[@]+"${staged_paths[@]}"}")
rename_sources=()
while IFS= read -r src; do rename_sources+=("$src"); done \
  < <(anchor_rename_sources "${named[@]+"${named[@]}"}")
named+=("${rename_sources[@]+"${rename_sources[@]}"}")
named_specs=()
while IFS= read -r spec; do named_specs+=("$spec"); done \
  < <(anchor_commit_pathspecs "${named[@]+"${named[@]}"}")

staged=0
if [[ ${#named_specs[@]} -gt 0 ]] && ! git diff --cached --quiet -- "${named_specs[@]}"; then staged=1; fi
stat=""
[[ "$staged" -eq 1 ]] && stat=$(git diff --cached --stat -- "${named_specs[@]+"${named_specs[@]}"}" | tail -1 | sed 's/^[[:space:]]*//')

branch=$(git branch --show-current 2>/dev/null || true)

default_branch=$(anchor_default_branch || true)

on_default=0
[[ -n "$branch" && "$branch" == "$default_branch" ]] && on_default=1

ahead=$(bash "$here/look-ahead.sh" 2>/dev/null || true)
if pushed_ref=$(anchor_pushed_ref); then
  unpushed_base=$(git rev-parse "$pushed_ref")
else
  unpushed_base=$(anchor_unpushed_base 2>/dev/null || true)
fi

config_json=$(anchor_config_json)
anchor_config_warnings >&2

echo "REPO_ROOT=$(git rev-parse --show-toplevel)"
echo "STAGED=$staged"
echo "OTHER_STAGED=$(anchor_other_staged_count "${named[@]+"${named[@]}"}")"
echo "RENAME_SOURCES=${#rename_sources[@]}"
echo "STAT=$stat"
echo "BRANCH=$branch"
echo "DEFAULT_BRANCH=$default_branch"
echo "ON_DEFAULT_BRANCH=$on_default"
echo "AHEAD=$ahead"
echo "UNPUSHED_BASE=$unpushed_base"
# squash-check emits SQUASH / SQUASH_FORCE_PUSH / ALLOW_MESSAGE_AMEND / PRIOR_SUBJECT / CR_REF / CR_URL.
# Runs in this script's cwd (already the target repo), so it needs no --repo.
bash "$here/squash-check.sh"
echo "ANCHOR_CONFIG=$config_json"
