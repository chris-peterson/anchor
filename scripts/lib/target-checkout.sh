#!/usr/bin/env bash
# Put the checkout on the branch a merge just landed on, holding the merged
# result: the step after a merge that MERGE-15 asks of merge.sh and
# merge-stack.sh alike.
#
# Sourced only.
#
#   anchor_checkout_target <branch>
#       Checks out <branch> and fast-forwards it from origin. Where another
#       worktree of this repo already has <branch> checked out, git refuses to
#       check it out a second time, so this worktree goes onto
#       origin/<branch>, detached, instead, and ANCHOR_TARGET_HELD_BY names the
#       worktree that holds the branch. That worktree is left where it is: it may
#       hold work in progress, another session's among it, and moving its
#       branch is its owner's step. Returns 1 with ANCHOR_TARGET_ERROR set where
#       the checkout, the fetch, or the fast-forward fails.
#
#   anchor_worktree_holding <branch>
#       The path of another worktree of this repo that has <branch> checked
#       out; returns 1 where none does.

ANCHOR_TARGET_HELD_BY=""
ANCHOR_TARGET_ERROR=""

# A path as the filesystem resolves it, so a worktree git lists under /var and
# a toplevel under /private/var (macOS's temp dir) compare equal.
anchor_physical_path() {
  (cd "$1" 2>/dev/null && pwd -P) || printf '%s' "$1"
}

anchor_worktree_holding() {
  local want="refs/heads/$1" here path="" line
  here=$(anchor_physical_path "$(git rev-parse --show-toplevel)")
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) path=${line#worktree } ;;
      "branch $want")
        if [[ "$(anchor_physical_path "$path")" != "$here" ]]; then
          printf '%s' "$path"
          return 0
        fi ;;
    esac
  done < <(git worktree list --porcelain 2>/dev/null)
  return 1
}

anchor_checkout_target() {
  local branch="$1" holder err
  ANCHOR_TARGET_HELD_BY="" ANCHOR_TARGET_ERROR=""
  if holder=$(anchor_worktree_holding "$branch"); then
    if ! err=$(git fetch --quiet origin "$branch" 2>&1); then
      ANCHOR_TARGET_ERROR="could not fetch $branch: $err"; return 1
    fi
    if ! err=$(git checkout --quiet --detach "origin/$branch" 2>&1); then
      ANCHOR_TARGET_ERROR="could not check out origin/$branch: $err"; return 1
    fi
    ANCHOR_TARGET_HELD_BY=$holder
    return 0
  fi
  if ! err=$(git checkout --quiet "$branch" 2>&1); then
    ANCHOR_TARGET_ERROR="could not check out $branch: $err"; return 1
  fi
  if ! err=$(git pull --quiet --ff-only 2>&1); then
    ANCHOR_TARGET_ERROR="could not fast-forward $branch: $err"; return 1
  fi
}
