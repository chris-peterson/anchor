#!/usr/bin/env bash
# The issue the `issue` skill reviews, as one file: its title, labels, and
# milestone as front matter over its body.
#
#   ---
#   title: Retry a dropped forge call once
#   labels: bug, forge
#   milestone: 2.4
#   ---
#
#   ## Context
#   …
#
# Why one file: the reviewer approves the issue, not just its body, so the
# metadata belongs in what they read and can edit with revdiff's `e`, rather
# than in a header beside it they can only comment on. A new issue's file is
# what's filed; an update's file is diffed against the same shape built from
# the issue as it stands, so a label added or a retitle shows as a changed line.
#
# Why a script (not skill prose): the shape is read back to drive the write, and
# reading it has one right answer — which key is which, `none` meaning empty,
# where the body starts, and on an update which labels were added or removed.
#
# The API a GitLab epic is written through can't set its milestone, so
# --no-milestone leaves that line out of what compose writes, and has split
# refuse one the reviewer added.
#
# compose   writes the file to stdout, from flags or from an issue's JSON as
#           either CLI prints it (`gh issue view --json title,body,labels,milestone`
#           or `glab issue view --output json`, or GitLab's epics API); a flag overrides the JSON.
# split     reads an approved file back. Writes the body alone beside the draft
#           (`<draft>.body.md`, under the same /tmp grant) for `--body-file` /
#           `description=@`, and prints the rest as KEY=value lines.
#           `--against <current>` compares it with the issue as it stood.
#
# Output lines of split (KEY=value, read from stdout):
#   TITLE=<title>
#   LABEL=<name>            one per label, in order
#   MILESTONE=<title>       empty for none
#   BODY_FILE=<path>
#   With --against:
#   TITLE_CHANGED=<0|1>
#   ADD_LABEL=<name>        on the draft, not on the issue
#   REMOVE_LABEL=<name>     on the issue, taken off in the draft
#   MILESTONE_CHANGED=<0|1> (MILESTONE= empty and 1 means clear it)
#   ISSUE_DRAFT_ERROR=<message>  the file isn't in the shape; nothing was written
#
# Exit codes: 0 ok · 1 a file not in the shape · 64 usage error
#
# Usage:
#   issue-draft.sh compose [--from-json <file>] [--title <t>] [--label <name>]...
#                          [--milestone <title> | --no-milestone] [--body <file>]
#   issue-draft.sh split <draft> [--against <current>] [--no-milestone]

set -euo pipefail

usage() {
  sed -n '/^# Usage:/,/^$/s/^#   //p' "$0" >&2
  exit 64
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# `none`, in any case, and an empty value both mean nothing set.
unset_value() {
  local v
  v=$(trim "$1")
  [[ -z "$v" ]] || [[ "$(tr '[:upper:]' '[:lower:]' <<<"$v")" == none ]]
}

compose() {
  local json="" title="" milestone="" body="" have_title=0 have_milestone=0 have_labels=0 no_milestone=0
  local -a labels=()
  while (($#)); do
    case "$1" in
      --from-json) json="${2:?--from-json needs a file}"; shift 2 ;;
      --title)     title="${2?}"; have_title=1; shift 2 ;;
      --label)     labels+=("${2:?--label needs a name}"); have_labels=1; shift 2 ;;
      --milestone) milestone="${2?}"; have_milestone=1; shift 2 ;;
      --no-milestone) no_milestone=1; shift ;;
      --body)      body="${2:?--body needs a file}"; shift 2 ;;
      *) usage ;;
    esac
  done
  ((no_milestone && have_milestone)) && usage
  if [[ -n "$json" ]]; then
    [[ -r "$json" ]] || { echo "issue-draft.sh: cannot read $json" >&2; exit 64; }
    ((have_title)) || title=$(jq -r '.title // ""' "$json")
    ((have_milestone)) || milestone=$(jq -r '.milestone.title // ""' "$json")
    if ! ((have_labels)); then
      while IFS= read -r l; do
        [[ -n "$l" ]] && labels+=("$l")
      done < <(jq -r '(.labels // [])[] | if type == "object" then .name else . end' "$json")
    fi
  fi
  [[ -z "$body" || -r "$body" ]] || { echo "issue-draft.sh: cannot read $body" >&2; exit 64; }

  local joined=""
  if ((${#labels[@]})); then
    joined=$(printf '%s, ' "${labels[@]}")
    joined="${joined%, }"
  fi
  printf -- '---\n'
  printf 'title: %s\n' "$title"
  printf 'labels: %s\n' "${joined:-none}"
  ((no_milestone)) || printf 'milestone: %s\n' "${milestone:-none}"
  printf -- '---\n\n'
  if [[ -n "$body" ]]; then
    cat "$body"
  elif [[ -n "$json" ]]; then
    jq -r '.body // .description // ""' "$json"
  fi
}

# Reads <file>'s front matter into the globals below, and its body into
# $parsed_body_file when one is named. Returns 1 with $parse_error set on a
# file not in the shape.
parsed_title="" parsed_milestone="" parse_error=""
parsed_labels=()
parse() {
  local file="$1" body_out="${2:-}" line n=0 key value seen=" " closed=0
  parsed_title="" parsed_milestone="" parse_error=""
  parsed_labels=()
  [[ -r "$file" ]] || { parse_error="cannot read $file"; return 1; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    if ((n == 1)); then
      [[ "$line" == "---" ]] || { parse_error="the file should open with a '---' line, then title, labels, and milestone"; return 1; }
      continue
    fi
    if [[ "$line" == "---" ]]; then
      closed=1
      break
    fi
    [[ -n "$(trim "$line")" ]] || continue
    if [[ "$line" != *:* ]]; then
      parse_error="line $n: '$line' is not a 'key: value' line"
      return 1
    fi
    key=$(trim "${line%%:*}")
    value=$(trim "${line#*:}")
    case "$key" in
      title|labels|milestone) ;;
      *) parse_error="line $n: '$key' is not one of title, labels, milestone"; return 1 ;;
    esac
    [[ "$seen" != *" $key "* ]] || { parse_error="line $n: '$key' is set twice"; return 1; }
    seen+="$key "
    case "$key" in
      title) parsed_title="$value" ;;
      milestone) unset_value "$value" || parsed_milestone="$value" ;;
      labels)
        if ! unset_value "$value"; then
          local l
          local -a parts
          IFS=',' read -r -a parts <<<"$value"
          for l in "${parts[@]}"; do
            l=$(trim "$l")
            [[ -n "$l" ]] && parsed_labels+=("$l")
          done
        fi
        ;;
    esac
  done < "$file"
  ((closed)) || { parse_error="the front matter has no closing '---' line"; return 1; }
  [[ -n "$parsed_title" ]] || { parse_error="the title is empty"; return 1; }
  if [[ -n "$body_out" ]]; then
    # Everything after the closing line, less the blank lines that separate it.
    awk '{ l = $0; sub(/\r$/, "", l) }
         f { if (!started && l ~ /^[[:space:]]*$/) next; started = 1; print; next }
         NR > 1 && l == "---" { f = 1 }' "$file" > "$body_out"
  fi
}

has_label() {
  local want="$1" l
  shift
  for l in "$@"; do
    [[ "$l" == "$want" ]] && return 0
  done
  return 1
}

split() {
  local draft="" against="" no_milestone=0
  while (($#)); do
    case "$1" in
      --against) against="${2:?--against needs a file}"; shift 2 ;;
      --no-milestone) no_milestone=1; shift ;;
      -*) usage ;;
      *) [[ -z "$draft" ]] || usage; draft="$1"; shift ;;
    esac
  done
  [[ -n "$draft" ]] || usage

  local cur_title="" cur_milestone=""
  local -a cur_labels=()
  if [[ -n "$against" ]]; then
    if ! parse "$against"; then
      echo "ISSUE_DRAFT_ERROR=the issue as it stood ($against): $parse_error"
      exit 1
    fi
    cur_title="$parsed_title" cur_milestone="$parsed_milestone"
    cur_labels=(${parsed_labels[@]+"${parsed_labels[@]}"})
  fi

  local body_file="${draft%.md}.body.md"
  if ! parse "$draft" "$body_file"; then
    echo "ISSUE_DRAFT_ERROR=$parse_error"
    exit 1
  fi

  if ((no_milestone)) && [[ -n "$parsed_milestone" ]]; then
    echo "ISSUE_DRAFT_ERROR=anchor can't set a GitLab epic's milestone, and the draft sets '$parsed_milestone'"
    exit 1
  fi

  local l
  echo "TITLE=$parsed_title"
  for l in ${parsed_labels[@]+"${parsed_labels[@]}"}; do
    echo "LABEL=$l"
  done
  echo "MILESTONE=$parsed_milestone"
  echo "BODY_FILE=$body_file"
  [[ -n "$against" ]] || return 0

  echo "TITLE_CHANGED=$([[ "$parsed_title" == "$cur_title" ]] && echo 0 || echo 1)"
  for l in ${parsed_labels[@]+"${parsed_labels[@]}"}; do
    has_label "$l" ${cur_labels[@]+"${cur_labels[@]}"} || echo "ADD_LABEL=$l"
  done
  for l in ${cur_labels[@]+"${cur_labels[@]}"}; do
    has_label "$l" ${parsed_labels[@]+"${parsed_labels[@]}"} || echo "REMOVE_LABEL=$l"
  done
  echo "MILESTONE_CHANGED=$([[ "$parsed_milestone" == "$cur_milestone" ]] && echo 0 || echo 1)"
}

case "${1:-}" in
  compose) shift; compose "$@" ;;
  split)   shift; split "$@" ;;
  *) usage ;;
esac
