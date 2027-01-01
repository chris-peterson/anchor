#!/usr/bin/env bash
# The keys a review is worked with, for a reviewer new to the tool, and the one
# switch that hides them once they know the keys (CONFIG-21).
#
# Sourced only.
#
#   anchor_hints_on               whether the hints are wanted: anchor.hints, else
#                                 true. One key for every review, so a dismissal
#                                 in one kind of review holds in the others
#   anchor_hints_hide             turn the hints off for every repo
#                                 (anchor.hints=false in the global config), and
#                                 print the path of a config that still turns
#                                 them on here, where one does
#   anchor_revdiff_hints <bin> [editor]
#                                 revdiff's keys for stepping and annotating, read
#                                 from the bindings <bin> has, and with <editor>
#                                 the key that opens the file in it
#   anchor_delete_note_key        revdiff's key for deleting a note, as inline
#                                 code, read from the bindings of the revdiff on
#                                 PATH; nothing where it has none
#   anchor_hints_file <bin> [editor]
#                                 the `(hints).md` a revdiff review lists beside
#                                 its context file: those keys in a box, and how
#                                 to stop showing the file; nothing when <bin>
#                                 names no keys
#   anchor_hints_off              how to hide the hints, last in an editor
#                                 review's keys

anchor_hints_on() {
  local v
  v=$(git config --type=bool --get anchor.hints) || return 0
  [[ "$v" == true ]]
}

# The reviewer's note on `(hints).md` is their approval of this one write. It is
# made here, by the script, rather than left to the agent, whose own write to the
# global config an unattended session's permission check refuses. A key closer
# to the repo still wins, so that one is named rather than silently obeyed.
anchor_hints_hide() {
  local origin
  git config --global anchor.hints false || return
  anchor_hints_on || return 0
  origin=$(git config --show-origin --get anchor.hints | cut -f1)
  origin=${origin#file:}
  [[ "$origin" == /* ]] || origin="$PWD/$origin"
  printf '%s\n' "$origin"
}

# The first key `--dump-keys` output on stdin maps to action $1, as inline code.
# shellcheck disable=SC2016
anchor_revdiff_key() {
  awk -v a="$1" '$1 == "map" && $3 == a { printf "`%s`", $2; exit }'
}

anchor_delete_note_key() {
  command -v revdiff >/dev/null || return 0
  { revdiff --dump-keys || true; } | anchor_revdiff_key delete_annotation
}

# Read from the bindings this revdiff actually has, so a remapped key is named
# as remapped: the hunk keys on one row, back on the left and on on the right,
# where the arrows cue the direction, then, after a blank row, one key row
# (lib/callout.sh's anchor_box_key) for each kind of note, and where the review
# names an editor, one for handing the file to it: the way to type a change
# rather than note it, offered per file beside the notes rather than as a review
# of its own (DIFF-45). A key whose action has none is left out, and a row with
# neither. The tab splits the hunk row across the box.
anchor_revdiff_hints() {
  local keys
  keys=$("$1" --dump-keys) || {
    echo "$1 --dump-keys failed, so (context).md names no keys" >&2
    return 0
  }
  local next prev line_note file_note edit_key="" out="" notes="" editor="${2:-}"
  next=$(anchor_revdiff_key next_hunk <<<"$keys"); prev=$(anchor_revdiff_key prev_hunk <<<"$keys")
  line_note=$(anchor_revdiff_key confirm <<<"$keys"); file_note=$(anchor_revdiff_key annotate_file <<<"$keys")
  [[ -z "$editor" ]] || edit_key=$(anchor_revdiff_key open_file_in_editor <<<"$keys")
  [[ -z "$prev$next" ]] || out="${prev:+$prev ← prev}"$'\t'"${next:+next → $next}"$'\n'
  [[ -z "$line_note" ]] || notes+=$(anchor_box_key "${line_note//\`/}" "note this line")$'\n'
  [[ -z "$file_note" ]] || notes+=$(anchor_box_key "${file_note//\`/}" "note this file")$'\n'
  [[ -z "$edit_key" ]] || notes+=$(anchor_box_key "${edit_key//\`/}" "edit this file in $editor")$'\n'
  [[ -z "$notes" ]] || out+="${out:+$'\n'}$notes"
  printf '%s' "$out"
}

# The file a revdiff review lists after (context).md, where a reviewer who wants
# the keys looks for them and one who knows them never opens it. Any note on it
# dismisses it, so how to stop seeing it is the file's last line.
# shellcheck disable=SC2016
anchor_hints_file() {
  local keys
  keys=$(anchor_revdiff_hints "$@")
  [[ -n "$keys" ]] || return 0
  printf '# Hints\n\n'
  anchor_box "$keys" Keys
  printf '\n%s\n' '*Leave a note anywhere in this file to stop showing it in every review (`anchor.hints`).*'
}

# In italics, since it is for the reader who already knows the keys.
# shellcheck disable=SC2016
anchor_hints_off() {
  printf '%s\n' '*To stop showing these keys: `git config --global anchor.hints false`*'
}
