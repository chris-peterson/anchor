#!/usr/bin/env bash
# The Review box of a revdiff review's (context).md: what the reviewer does in
# this step, and nothing about what happens after it: the ways of being done,
# in one column of keys. revdiff quits one way and exits the same for "nothing to say" as for
# "discarded what I said", so a quit with nothing in it is asked about in the
# pane (DIFF-49), and `ZZ` and `ZQ` are that quit and its answer typed together.
#
# The keys that step through the review and leave notes aren't here: they are
# a file of their own, `(hints).md`, which the revdiff adapter lists after this
# one while the hints are on (lib/hints.sh, CONFIG-21).
#
# Sourced only; the caller sources lib/callout.sh and lib/hints.sh first.
#
#   anchor_review_box [--about <text>] <approve> <reject>
#                         the box for a review that ends approved or rejected:
#                         <approve> and <reject> are what the `ZZ` and `ZQ`
#                         rows say. With hints on, <about> comes first, then
#                         the done rows; with hints off the done rows alone
#   anchor_items_box [<key>]
#                         the box for a review of items (a batch, a review
#                         round's items pass): how to answer an item, which is
#                         what a note means here rather than a key, and the
#                         `q` row, since the pane's confirm dialog asks for the
#                         choice. <key> is revdiff's key for deleting a note, in
#                         inline code, given where a deleted note skips its item
#   anchor_verdict_lines <file>
#                         where the choices sit in <file>, as `accept\t<n>` and
#                         `reject\t<n>` for the `ZZ` and `ZQ` rows; nothing for
#                         a file without the box

ANCHOR_REVIEW_BOX_TITLE="Review"

anchor_review_box() {
  local about="" finish
  while [[ "${1:-}" == --* ]]; do
    case "$1" in
      --about) about=$2 ;;
      *) echo "anchor_review_box: unknown option $1" >&2; return 64 ;;
    esac
    shift 2
  done
  finish=$(anchor_box_key q done; anchor_box_key ZZ "$1"; anchor_box_key ZQ "$2")
  anchor_hints_on || about=""
  anchor_box "$(printf '%s\n' ${about:+"$about"} ${about:+''} "$finish")" "$ANCHOR_REVIEW_BOX_TITLE"
}

# shellcheck disable=SC2016
anchor_items_box() {
  anchor_box "$(printf '%s\n' \
    'Answer each item on its note:' \
    '- accept it: do nothing, or say `+`' \
    '- edit it: say what you want instead' \
    "- skip it: ${1:+delete the note ($1), or }say \`-\` or \`skip\`" \
    'Note anywhere else to add something new.' \
    '' \
    "$(anchor_box_key q "done, then confirm")")" \
    "$ANCHOR_REVIEW_BOX_TITLE"
}

anchor_verdict_lines() {
  [[ -f "$1" ]] || return 0
  awk -v top="╭─ $ANCHOR_REVIEW_BOX_TITLE " '
    index($0, top) == 1 { on = 1; next }
    on && /^╰/ { exit }
    on {
      row = $0; sub(/^│ /, "", row)
      if (index(row, "`ZZ` ") == 1) print "accept\t" NR
      else if (index(row, "`ZQ` ") == 1) print "reject\t" NR
    }
  ' "$1"
}
