#!/usr/bin/env bash
# Functional test for scripts/lib/forge-cli.sh (anchor_forge), and a guard that
# every forge CLI capture in scripts/ goes through it.
#
# gh 2.108.0 began following a successful `gh pr view` with a `hint: … gh event
# listen` block on stderr. Scripts that captured the CLI as `$(gh … 2>&1)` fed
# that hint to jq along with the JSON, and died on a parse error with the CLI
# having succeeded: /anchor:review stopped before it started. The guard holds
# the whole bug class, not the one call that surfaced it, since glab and gh both
# have other stderr notices (updates, deprecations) waiting to do the same.
# ci-platforms: linux macos windows
#   The helper takes a temp file from whichever mktemp the shell resolves.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/.."
# shellcheck source=../scripts/lib/forge-cli.sh
source "$root/scripts/lib/forge-cli.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-forge-cli-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export TMPDIR="$work/tmp"
mkdir -p "$TMPDIR"

# A CLI that answers on stdout and chatters on stderr, failing when asked.
chatty() {
  echo '{"number":7}'
  echo 'hint: use gh event listen instead of polling' >&2
  [[ "${1:-}" != fail ]] || { echo 'HTTP 404: Not Found' >&2; return 4; }
}

# --- Success: stdout only -----------------------------------------------------
out=$(anchor_forge chatty)
[[ "$out" == '{"number":7}' ]] || fail "success should carry stdout alone, got: $out"
jq -e '.number == 7' <<<"$out" >/dev/null || fail "success output should parse as JSON"
ok "a successful call drops what the CLI wrote to stderr"

# --- Failure: the CLI's complaint first, and its status ----------------------
set +e
out=$(anchor_forge chatty fail); rc=$?
set -e
[[ $rc -eq 4 ]] || fail "failure should return the CLI's status, got $rc"
[[ "$(head -1 <<<"$out")" == 'hint: use gh event listen instead of polling' ]] \
  || fail "failure should lead with stderr: $out"
grep -q '^HTTP 404: Not Found$' <<<"$out" || fail "failure should carry the error: $out"
grep -q '^{"number":7}$' <<<"$out" || fail "failure should still carry stdout: $out"
ok "a failed call returns the CLI's status with its stderr, then its stdout"

# --- Nothing left behind ------------------------------------------------------
[[ -z "$(ls -A "$TMPDIR")" ]] || fail "temp files left behind: $(ls -A "$TMPDIR")"
ok "the stderr temp file is removed either way"

# --- Guard: no capture of a forge CLI merges stderr into what it parses ------
# Walks each `$(gh …)`, `$(glab …)`, `$("$@" …)` and `$("${cmd[@]}" …)` capture
# to its closing paren, quotes and nested `$(…)` included, and reports one that
# ends in `2>&1`. A capture that reads both streams on purpose carries a
# `# forge-stderr: <why>` comment on the line above it.
merged_captures() {
  awk -v sq="'" '
    { src = src $0 "\n" }
    END {
      n = length(src)
      line = 1
      for (i = 1; i <= n; i++) {
        c = substr(src, i, 1)
        if (c == "\n") { line++; continue }
        if (c != "$" || substr(src, i + 1, 1) != "(") continue
        rest = substr(src, i + 2, 8)
        if (rest !~ /^(gh |glab |"\$@"|"\$\{)/) continue
        # A capture quoted in a comment documents the pattern; it never runs.
        ls = i; while (ls > 1 && substr(src, ls - 1, 1) != "\n") ls--
        if (substr(src, ls, i - ls) ~ /^[ \t]*#/) continue
        # Walk to the matching paren. Each nesting level has its own quote
        # state, so a `"$(cat "$f")"` inside the capture opens a fresh level
        # rather than closing the outer quote.
        depth = 1; q[1] = ""; j = i + 2
        while (j <= n && depth > 0) {
          d = substr(src, j, 1)
          if (q[depth] == sq) {
            if (d == sq) q[depth] = ""
          } else if (d == "\\") { j += 2; continue }
          else if (d == "$" && substr(src, j + 1, 1) == "(") { depth++; q[depth] = ""; j++ }
          else if (q[depth] == "\"") {
            if (d == "\"") q[depth] = ""
          } else if (d == sq || d == "\"") q[depth] = d
          else if (d == "(") { depth++; q[depth] = "" }
          else if (d == ")") depth--
          j++
        }
        body = substr(src, i, j - i)
        if (body ~ /2>&1[ \t\n\\]*\)$/) {
          # The line above the capture, for a forge-stderr justification.
          start = i; while (start > 1 && substr(src, start - 1, 1) != "\n") start--
          prev_end = start - 1; prev = prev_end
          while (prev > 1 && substr(src, prev - 1, 1) != "\n") prev--
          above = substr(src, prev, prev_end - prev)
          if (above !~ /#[ \t]*forge-stderr:/) print FILENAME ":" line
        }
      }
    }' "$1"
}

files=()
while IFS= read -r f; do files+=("$root/$f"); done \
  < <(git -C "$root" ls-files 'scripts/*.sh' 'scripts/**/*.sh' 'hooks/*.sh')
[[ ${#files[@]} -gt 10 ]] || fail "found too few scripts to sweep: ${#files[@]}"

# The guard can fail: a fixture with the defect is reported, its justified twin
# is not.
cat > "$work/fixture.sh" <<'EOF'
json=$(gh pr view --json number 2>&1)
raw=$(gh api graphql -f query='
  query { viewer { login } }' 2>&1) \
  || die
wrapped=$("$@" 2>&1)
nested=$(glab mr create --description "$(cat "$body")" 2>&1)
# forge-stderr: gh auth status reports on stderr
status=$(gh auth status 2>&1)
fine=$(anchor_forge gh pr view --json number)
# A comment quoting out=$(gh pr view 2>&1) is documentation.
EOF
found=$(merged_captures "$work/fixture.sh" | sed 's/.*://' | tr '\n' ' ')
[[ "$found" == "1 2 5 6 " ]] || fail "the guard should report lines 1, 2, 5 and 6 of the fixture, got: $found"
ok "the guard reports a merged capture, multi-line, wrapped and nested, and passes a justified or commented one"

offenders=""
for f in "${files[@]}"; do
  o=$(merged_captures "$f")
  [[ -z "$o" ]] || offenders+="$o"$'\n'
done
[[ -z "$offenders" ]] || fail "forge CLI captures merging stderr into parsed output (use anchor_forge):
${offenders//$root\//}"
ok "every forge CLI capture in scripts/ keeps stderr out of what it parses"
