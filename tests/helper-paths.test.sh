#!/usr/bin/env bash
# A script moves into the repo --repo names (scripts/lib/resolve-context.sh), so
# a path to one of its own helpers has to hold after the move, however the script
# itself was invoked (TARGET-12). Run by a relative path, as someone working on
# the plugin does, a path relative to the invocation points into the target repo.
set -euo pipefail

# Hermetic: ignore the user's global/system git config.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here/.."

command -v jq >/dev/null || { echo "SKIP: jq not installed"; exit 0; }

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }
val()  { sed -n "s/^$1=//p" <<<"$2"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-helper-paths-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# --- by reading them: every script that moves, and every library ----------
# A lookup is safe when it is resolved to an absolute path with `cd … && pwd`.
# `bash "${BASH_SOURCE[0]}"` is a script running itself in a subcommand that
# doesn't move.
relative_lookups() {
  local f move
  for f in scripts/*.sh; do
    move=$(grep -n '^ *ctx_resolve_repo' "$f" | head -1 | cut -d: -f1 || true)
    [[ -n "$move" ]] || continue
    awk -v f="$f" -v move="$move" '
      /^here=/ && !/&& pwd\)"$/     { relative = 1 }
      NR <= move                    { next }
      /^ *bash "\$\{BASH_SOURCE/    { next }
      /BASH_SOURCE/ && !/&& pwd\)/  { print f ":" NR ": " $0 }
      relative && /\$here/          { print f ":" NR ": " $0 }' "$f"
  done
  # A library is sourced before the move and its functions run after it, so an
  # indented lookup is one made after the move.
  awk '/^[[:space:]]/ && /BASH_SOURCE/ { print FILENAME ":" FNR ": " $0 }' scripts/lib/*.sh
}
found=$(relative_lookups)
[ -z "$found" ] || fail "helper paths that break once the script moves into --repo:
$found"
ok "no script looks up a helper by a relative path after moving into --repo"

# --- by running them, from the plugin's directory against another repo ----
repo="$work/repo"
git init --quiet -b main "$repo"
git -C "$repo" config user.email t@example.com
git -C "$repo" config user.name T
git -C "$repo" config commit.gpgsign false
printf 'seed\n' > "$repo/seed.txt"; git -C "$repo" add -A; git -C "$repo" commit --quiet -m seed
git init --quiet --bare "$work/remote.git"
git -C "$repo" remote add origin "$work/remote.git"
git -C "$repo" push --quiet -u origin main
git -C "$repo" remote set-head origin main
git -C "$repo" checkout --quiet -b feat
printf 'change\n' > "$repo/a.txt"

out=$(bash scripts/commit-preflight.sh --repo "$repo" --path a.txt 2>"$work/err") \
  || fail "commit-preflight.sh failed: $(cat "$work/err")"
[ "$(val STAGED "$out")" = 1 ] || fail "commit-preflight.sh should stage a.txt: $out"
[ -n "$(val SQUASH "$out")" ]  || fail "commit-preflight.sh lost the squash gate: $out"
ok "commit-preflight.sh, run by a relative path, reaches its helpers"

out=$(bash scripts/review-diff.sh --probe --local --repo "$repo" 2>"$work/err") \
  || fail "review-diff.sh --probe failed: $(cat "$work/err")"
! grep -q 'No such file\|command not found' "$work/err" || fail "review-diff.sh lost a helper: $(cat "$work/err")"
[ "$(val REVIEW_PRELOADS "$out")" = 1 ] || fail "review-diff.sh lost its diff adapter: $out"
ok "review-diff.sh, run by a relative path, reaches its helpers"

digest=$( ( cd "$repo" && source "$here/../scripts/lib/stage-paths.sh" && anchor_index_digest a.txt ) )
printf 'Add a\n' > "$work/msg"
out=$(bash scripts/commit.sh --repo "$repo" --mode new --message-file "$work/msg" \
        --reviewed-index "$digest" --path a.txt 2>"$work/err") \
  || fail "commit.sh failed after its push: $(cat "$work/err")"
grep -q '^codes.bridgeai.anchor/commit.pushed ' <<<"$out" || fail "commit.sh did not announce the push: $out"
ok "commit.sh, run by a relative path, reaches its helpers"

echo "# all checks passed"
