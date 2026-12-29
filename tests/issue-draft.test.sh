#!/usr/bin/env bash
# Functional test for scripts/issue-draft.sh: an issue under review is one file,
# its title, labels, and milestone as front matter over the body, composed from
# flags or from either forge's issue JSON and read back to drive the write
# (ISSUES-11, ISSUES-10).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
draft_sh="$here/../scripts/issue-draft.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
ok()   { echo "ok - $*"; }
key()  { sed -n "s/^$2=//p" <<<"$1"; }
keys() { sed -n "s/^$2=//p" <<<"$1" | paste -sd '|' -; }

work="$(mktemp -d "${TMPDIR:-/tmp}/anchor-issue-draft-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

printf '## Context\n\nWhy it matters.\n\n---\n\nA rule in the body.\n' > "$work/body.md"

# --- compose from flags ------------------------------------------------------
bash "$draft_sh" compose --title 'Retry a dropped call' --label bug --label forge \
  --milestone 2.4 --body "$work/body.md" > "$work/new.md"
[ "$(sed -n 1,5p "$work/new.md")" = $'---\ntitle: Retry a dropped call\nlabels: bug, forge\nmilestone: 2.4\n---' ] \
  || fail "compose front matter: $(cat "$work/new.md")"
[ "$(sed -n 6p "$work/new.md")" = '' ] || fail "a blank line separates the body"
[ "$(sed -n 7p "$work/new.md")" = '## Context' ] || fail "the body follows: $(cat "$work/new.md")"
bash "$draft_sh" compose --title 'Bare' > "$work/bare.md"
grep -qx 'labels: none' "$work/bare.md" || fail "no labels reads none: $(cat "$work/bare.md")"
grep -qx 'milestone: none' "$work/bare.md" || fail "no milestone reads none: $(cat "$work/bare.md")"
ok "compose: front matter over the body, none where nothing is set"

# --- compose from each forge's JSON -----------------------------------------
cat > "$work/gh.json" <<'EOF'
{"title":"Old title","body":"old body\n","labels":[{"name":"bug"},{"name":"docs"}],"milestone":{"title":"2.3"}}
EOF
cat > "$work/glab.json" <<'EOF'
{"title":"Old title","description":"old body\n","labels":["bug","docs"],"milestone":{"title":"2.3"}}
EOF
bash "$draft_sh" compose --from-json "$work/gh.json" > "$work/gh.md"
bash "$draft_sh" compose --from-json "$work/glab.json" > "$work/glab.md"
cmp -s "$work/gh.md" "$work/glab.md" || fail "both forges compose the same file: $(diff "$work/gh.md" "$work/glab.md")"
grep -qx 'labels: bug, docs' "$work/gh.md" || fail "labels from JSON: $(cat "$work/gh.md")"
grep -qx 'milestone: 2.3' "$work/gh.md" || fail "milestone from JSON: $(cat "$work/gh.md")"
grep -qx 'old body' "$work/gh.md" || fail "body from JSON: $(cat "$work/gh.md")"
printf '{"title":"T","body":"b","labels":[],"milestone":null}' > "$work/none.json"
bash "$draft_sh" compose --from-json "$work/none.json" > "$work/none.md"
grep -qx 'milestone: none' "$work/none.md" || fail "a null milestone reads none: $(cat "$work/none.md")"
bash "$draft_sh" compose --from-json "$work/gh.json" --label bug --label docs --label forge \
  --body "$work/body.md" > "$work/upd.md"
grep -qx 'title: Old title' "$work/upd.md" || fail "the title rides from the JSON: $(cat "$work/upd.md")"
grep -qx 'labels: bug, docs, forge' "$work/upd.md" || fail "a flag overrides the JSON: $(cat "$work/upd.md")"
ok "compose: gh and glab JSON give the same file, and a flag overrides it"

# A GitLab epic: the epics API's JSON, whose milestone can't be set there.
printf '{"iid":1,"title":"Unify","description":"why\\n","labels":["api"]}' > "$work/epic.json"
bash "$draft_sh" compose --from-json "$work/epic.json" --no-milestone > "$work/epic.md"
[ "$(sed -n 1,4p "$work/epic.md")" = $'---\ntitle: Unify\nlabels: api\n---' ] || fail "an epic's file has no milestone line: $(cat "$work/epic.md")"
o=$(bash "$draft_sh" split "$work/epic.md" --against "$work/epic.md" --no-milestone)
[ "$(key "$o" MILESTONE_CHANGED)" = 0 ] || fail "an epic splits with no milestone: $o"
printf -- '---\ntitle: Unify\nlabels: api\nmilestone: 2.4\n---\n\nwhy\n' > "$work/epic-ms.md"
rc=0; o=$(bash "$draft_sh" split "$work/epic-ms.md" --no-milestone) || rc=$?
[ "$rc" = 1 ] || fail "a milestone added to an epic should exit 1, got $rc: $o"
[[ "$(key "$o" ISSUE_DRAFT_ERROR)" == *"can't set a GitLab epic's milestone"* ]] || fail "a refused milestone should say why: $o"
rc=0; bash "$draft_sh" compose --title T --milestone 2.4 --no-milestone >/dev/null 2>&1 || rc=$?
[ "$rc" = 64 ] || fail "--milestone with --no-milestone is a usage error, got $rc"
ok "--no-milestone: an epic's file has no milestone, and refuses one added"

# --- split ------------------------------------------------------------------
o=$(bash "$draft_sh" split "$work/new.md")
[ "$(key "$o" TITLE)" = 'Retry a dropped call' ] || fail "split title: $o"
[ "$(keys "$o" LABEL)" = 'bug|forge' ] || fail "split labels: $o"
[ "$(key "$o" MILESTONE)" = '2.4' ] || fail "split milestone: $o"
[ "$(key "$o" BODY_FILE)" = "$work/new.body.md" ] || fail "the body lands beside the draft: $o"
cmp -s "$work/body.md" "$work/new.body.md" || fail "the body round-trips, its own --- included: $(cat "$work/new.body.md")"
o=$(bash "$draft_sh" split "$work/bare.md")
[ -z "$(key "$o" LABEL)" ] && [ -z "$(key "$o" MILESTONE)" ] || fail "none splits to nothing: $o"
ok "split: the front matter back as keys, and the body alone beside the draft"

# A reviewer's hand edit: spacing, case, CRLF, a colon in the title.
printf -- '---\r\ntitle:  Fix: the thing \r\nlabels: bug ,  ui\r\nmilestone: NONE\r\n---\r\n\r\nbody\r\n' > "$work/hand.md"
o=$(bash "$draft_sh" split "$work/hand.md")
[ "$(key "$o" TITLE)" = 'Fix: the thing' ] || fail "a colon in the title survives: $o"
[ "$(keys "$o" LABEL)" = 'bug|ui' ] || fail "labels trimmed: $o"
[ -z "$(key "$o" MILESTONE)" ] || fail "NONE reads as none: $o"
grep -q '^body' "$work/hand.body.md" || fail "the body after CRLF front matter: $(cat "$work/hand.body.md")"
ok "split: tolerates a hand edit"

bad() {
  local name="$1" content="$2" rc=0 out
  printf '%s' "$content" > "$work/$name.md"
  out=$(bash "$draft_sh" split "$work/$name.md") || rc=$?
  [ "$rc" = 1 ] || fail "$name should exit 1, got $rc: $out"
  [ -n "$(key "$out" ISSUE_DRAFT_ERROR)" ] || fail "$name should say why: $out"
  [ -z "$(key "$out" TITLE)" ] || fail "$name should print nothing else: $out"
}
bad no-front $'just a body\n'
bad unclosed $'---\ntitle: T\n\nbody\n'
bad typo $'---\ntitle: T\nlabel: bug\n---\n'
bad twice $'---\ntitle: T\ntitle: U\n---\n'
bad no-title $'---\ntitle:\nlabels: bug\n---\nbody\n'
ok "split: a file not in the shape is refused, naming why"

# --- split --against: what an update changes --------------------------------
cp "$work/gh.md" "$work/current.md"
printf -- '---\ntitle: New title\nlabels: bug, forge\nmilestone: 2.4\n---\n\nnew body\n' > "$work/edited.md"
o=$(bash "$draft_sh" split "$work/edited.md" --against "$work/current.md")
[ "$(key "$o" TITLE_CHANGED)" = 1 ] || fail "retitle: $o"
[ "$(keys "$o" ADD_LABEL)" = forge ] || fail "added label: $o"
[ "$(keys "$o" REMOVE_LABEL)" = docs ] || fail "removed label: $o"
[ "$(key "$o" MILESTONE_CHANGED)" = 1 ] || fail "milestone change: $o"
o=$(bash "$draft_sh" split "$work/current.md" --against "$work/current.md")
[ "$(key "$o" TITLE_CHANGED)$(key "$o" MILESTONE_CHANGED)" = 00 ] || fail "unchanged: $o"
[ -z "$(key "$o" ADD_LABEL)$(key "$o" REMOVE_LABEL)" ] || fail "no label change: $o"
printf -- '---\ntitle: Old title\nlabels: bug, docs\nmilestone: none\n---\n\nold body\n' > "$work/cleared.md"
o=$(bash "$draft_sh" split "$work/cleared.md" --against "$work/current.md")
[ "$(key "$o" MILESTONE_CHANGED)" = 1 ] && [ -z "$(key "$o" MILESTONE)" ] || fail "a cleared milestone: $o"
ok "split --against: the retitle, the labels added and removed, the milestone"

rc=0; bash "$draft_sh" bogus >/dev/null 2>&1 || rc=$?
[ "$rc" = 64 ] || fail "an unknown subcommand is a usage error, got $rc"
rc=0; bash "$draft_sh" split >/dev/null 2>&1 || rc=$?
[ "$rc" = 64 ] || fail "split with no file is a usage error, got $rc"
ok "usage errors exit 64"
