#!/usr/bin/env bash
# List the lines of a drafted CR description that break a prose rule a script
# can see, before the draft goes to review:
#
#   minimizer    the line says how small the change is ("the only change",
#                "one-line fix", "is the whole change"), which primes a reviewer
#                to look less closely (guides/loaded-framing.md)
#   dependency   with --forge gitlab, the line restates an ordering dependency
#                ("Depends on group/project!12") that GitLab shows beside the
#                description (PREPARE-12)
#
# It knows a short list of phrasings, so a clean result isn't a clean draft: the
# guide's other patterns are the drafter's to read for. Fenced blocks, inline
# code, HTML comments, and link destinations are skipped.
#
# Output, one line per finding, then the count:
#
#   PROSE <line> <minimizer|dependency> <phrase>: <line text>
#   PROSE_FINDINGS=<n>
#
# Usage:
#   prose-check.sh [--forge github|gitlab] <draft.md>
#
# Exit codes:
#   0   no findings
#   1   at least one finding
#   64  usage error
#   66  the draft is unreadable

set -euo pipefail

usage() { echo "usage: prose-check.sh [--forge github|gitlab] <draft.md>" >&2; exit 64; }

forge=""
draft=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --forge)
      forge="${2:-}"
      [[ "$forge" == github || "$forge" == gitlab ]] || usage
      shift 2 ;;
    -*) usage ;;
    *) [[ -z "$draft" ]] || usage; draft="$1"; shift ;;
  esac
done
[[ -n "$draft" ]] || usage
[[ -r "$draft" && -f "$draft" ]] || { echo "prose-check.sh: cannot read $draft" >&2; exit 66; }

awk -v forge="$forge" '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }

function report(line, kind, phrase, text) {
  phrase = trim(phrase)
  sub(/ \.$/, "", phrase)
  printf "PROSE %d %s %s: %s\n", line, kind, phrase, trim(text)
  findings++
}

# The line as lowercase words, with each run of sentence punctuation as " . ",
# so a pattern can ask for a word boundary or the end of a clause without \b,
# which awks disagree about.
function words(s) {
  gsub(/\]\([^)]*\)/, "] ", s)
  s = tolower(s)
  gsub(/[.,;:!?()]+/, " . ", s)
  gsub(/[^a-z0-9.]+/, " ", s)
  return " " s " . "
}

BEGIN {
  thing = "(change|edit|fix|diff|tweak|patch)"
  n = 0
  pat[++n] = " the (only|sole|one) ((code|file|functional|real|actual) )?" thing " "
  pat[++n] = " only " thing "( here| in this [a-z]+)? +[.] "
  pat[++n] = " (is|s|are) the (whole|entire) " thing " "
  pat[++n] = " the (whole|entire) " thing " (is|lives|sits|amounts) "
  pat[++n] = " (tiny|trivial|small|minor|simple|quick|little) " thing " "
  pat[++n] = " (one|single) line " thing " "
  pat[++n] = " one liner "
  pat[++n] = " just (a|one|[0-9]+) (single )?(line|file)s? "
  pat[++n] = " only (one|two|a few|[0-9]+) (line|file)s? (change|changes|changed|touched) "
  ref = "([^ ]*![0-9]+|[^ ]*merge_requests/[0-9]+)"
  order = "(depends on|blocked by|(must|should|has to|needs to) (merge|land) after)"
}

{
  if (fence != "") {
    if ($0 ~ ("^[ \t]*" fence)) fence = ""
    next
  }
  if ($0 ~ /^[ \t]*```/) { fence = "```"; next }
  if ($0 ~ /^[ \t]*~~~/) { fence = "~~~"; next }
  if (in_comment) { if (index($0, "-->")) in_comment = 0; next }
  text = $0
  gsub(/`[^`]*`/, " code ", text)
  if (index(text, "<!--")) {
    if (!index(substr(text, index(text, "<!--") + 4), "-->")) in_comment = 1
    text = substr(text, 1, index(text, "<!--") - 1)
  }
  if (trim(text) == "") next

  w = words(text)
  for (i = 1; i <= n; i++) {
    if (match(w, pat[i])) {
      report(FNR, "minimizer", substr(w, RSTART, RLENGTH), $0)
      break
    }
  }

  if (forge != "gitlab") next
  low = tolower(text)
  if (match(low, order ".*" ref)) {
    match(low, order)
    report(FNR, "dependency", substr(low, RSTART, RLENGTH), $0)
  } else if (heading && low ~ ref) {
    report(heading, "dependency", heading_text, heading_text)
  }
  # A heading or a bare label is a finding only when a CR is listed under it.
  heading = 0
  if (low ~ /^[ \t#*_]*(depends on|dependency|dependencies|blocked by)[ \t:*_]*$/) {
    heading = FNR
    heading_text = trim($0)
  }
}

END {
  printf "PROSE_FINDINGS=%d\n", findings
  exit (findings ? 1 : 0)
}
' "$draft"
