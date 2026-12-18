#!/usr/bin/env bash
# Run a forge CLI (gh / glab) and keep its stderr out of what the caller parses.
#
# Sourced, not executed. Both CLIs write more than errors to stderr: gh 2.108.0
# follows a successful `gh pr view` with a `hint: … gh event listen` block, glab
# announces its own updates, and either may print a deprecation notice. A
# capture written `out=$(gh … 2>&1)` folds that text into the JSON the next `jq`
# reads, and the script dies on a parse error with the CLI having succeeded.
#
# anchor_forge gives a capture the split it needs: stdout alone when the command
# succeeds, and the CLI's own complaint when it fails, which is the one reason a
# caller merged stderr in the first place.
#
#   out=$(anchor_forge gh pr view 7 --json number) \
#     || die "gh pr view failed: $(head -1 <<<"$out")"
#
# On success it prints the command's stdout and drops its stderr. On failure it
# prints stderr, then stdout, and returns the command's status. A capture that
# genuinely reads both streams on success (`gh auth status` reports on stderr)
# keeps its `2>&1` and says why on the line above it, in a `# forge-stderr:`
# comment; tests/forge-cli.test.sh holds every other capture to this helper.
anchor_forge() {
  local err out rc=0
  err=$(mktemp "${TMPDIR:-/tmp}/anchor-forge-stderr.XXXXXX") || return 1
  out=$("$@" 2>"$err") || rc=$?
  if ((rc != 0)); then
    cat "$err"
    [[ -z "$out" ]] || printf '%s\n' "$out"
  elif [[ -n "$out" ]]; then
    printf '%s\n' "$out"
  fi
  rm -f "$err"
  return "$rc"
}
