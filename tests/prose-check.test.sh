#!/usr/bin/env bash
# Functional test for scripts/prose-check.sh — the size claims and restated
# ordering dependencies a drafted CR description is checked for before review.
# ci-platforms: linux macos windows
#   The scan is one awk program, and BSD awk, gawk, and mawk differ in what
#   regex syntax they accept.
# shellcheck disable=SC2016  # the drafts under test carry literal backticks

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/../scripts/prose-check.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-prose-check-test.XXXXXX")"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# run <text> [args...] — sets rc and out
run() {
  printf '%s\n' "$1" > "$work/draft.md"
  shift
  rc=0
  out="$(bash "$check" "$@" "$work/draft.md")" || rc=$?
}

flags() {
  run "$1" "${@:3}"
  [[ "$rc" == 1 ]] || fail "expected a $2 finding, got rc=$rc for: $1"
  grep -q "^PROSE 1 $2 " <<<"$out" || fail "expected PROSE 1 $2 for: $1; got: $out"
}

passes() {
  run "$1" "${@:2}"
  [[ "$rc" == 0 && "$out" == "PROSE_FINDINGS=0" ]] || fail "expected no finding for: $1; got rc=$rc: $out"
}

# --- size claims --------------------------------------------------------------
flags '- [`ci.yml`](https://forge.example/x#L8) the only change; the image is new' minimizer
flags '- [`ci.yml`](anchor:ci.yml#image): only change' minimizer
flags '- [`ci.yml`](anchor:ci.yml#image) is the whole change' minimizer
flags 'The whole change is prose.' minimizer
flags "That's the entire change." minimizer
flags 'The only code change is in the parser.' minimizer
flags 'A one-line fix in the parser.' minimizer
flags 'Just a one-liner.' minimizer
flags 'Tiny change to the retry count.' minimizer
flags 'Only 3 lines changed.' minimizer
ok "a line saying how small the change is, is a finding"

passes 'Retries now stop after three attempts.'
passes 'Only change the pin when the image is rebuilt.'
passes 'The review shows the whole change, then the fixes.'
passes 'The groups hold every image, not just the candidates.'
passes 'The parser reads only one file.'
ok "the same words about something else are not"

passes 'Prints `the only change` when nothing else moved.'
passes $'```text\nthe only change\n```'
passes $'<!-- the only change\nA one-line fix -->'
passes '[the parser](https://forge.example/the-only-change)'
ok "code, comments, and link destinations are skipped"

run $'First.\n\nThe only change is here.\nA tiny fix.'
[[ "$rc" == 1 ]] || fail "expected rc=1, got $rc"
grep -q '^PROSE 3 minimizer the only change: The only change is here\.$' <<<"$out" || fail "wrong line or phrase: $out"
grep -q '^PROSE 4 minimizer ' <<<"$out" || fail "missed the second line: $out"
grep -q '^PROSE_FINDINGS=2$' <<<"$out" || fail "wrong count: $out"
ok "each finding names its line and phrase"

# --- restated dependencies ----------------------------------------------------
flags 'Depends on group/project!12' dependency --forge gitlab
flags '**Depends on** !12, which publishes the image.' dependency --forge gitlab
flags 'Depends on https://gitlab.example/g/p/-/merge_requests/12' dependency --forge gitlab
flags 'Must merge after !12.' dependency --forge gitlab
flags 'Blocked by [the image](https://gitlab.example/g/p/-/merge_requests/12)' dependency --forge gitlab
flags $'## Depends on\n\n- group/project!12' dependency --forge gitlab
ok "a dependency GitLab shows is a finding"

passes 'The checkout test depends on the sandbox being up.' --forge gitlab
passes $'## Dependencies\n\n- Bumps the HTTP client to 4.2' --forge gitlab
passes 'The image is not published until group/project!12 merges, so this pipeline fails until then.' --forge gitlab
ok "a dependency on something else, or a consequence of the order, is not"

passes 'Depends on #12' --forge github
passes 'Depends on group/project!12'
ok "off GitLab the line may be the only signal, so it stays"

# --- usage --------------------------------------------------------------------
rc=0; bash "$check" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 64 ]] || fail "no draft should exit 64, got $rc"
rc=0; bash "$check" --forge svn "$work/draft.md" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 64 ]] || fail "an unknown forge should exit 64, got $rc"
rc=0; bash "$check" "$work/absent.md" >/dev/null 2>&1 || rc=$?
[[ "$rc" == 66 ]] || fail "an unreadable draft should exit 66, got $rc"
ok "usage errors"
