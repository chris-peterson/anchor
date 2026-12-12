#!/usr/bin/env bash
# PreToolUse hook on Bash: deny a raw forge mutation that an anchor skill owns,
# and name the skill in the reason; and deny a branch cut from a default branch
# that is behind origin's, naming the script that cuts it fresh.
#
# The ambient rules ask the agent to route these through the skills, and asking
# is all they do. A session that loses the thread mid-skill — a compaction, a
# denied call it routes around, a confirmation it reads off an earlier "lgtm" —
# reaches for the bare command, or hands it to the user to run with `!`. The rule
# is already in context at that moment and didn't hold; a deny does, in every
# permission mode.
#
# The skills' own write step runs through a script (scripts/release-publish.sh,
# scripts/prepare-review.sh), so the raw command never appears in the Bash call
# this hook sees: the script's path is the allowed route, with no marker to forge
# or keep in step.
#
# Each rule's reason opens with a stable marker, `[anchor:<rule>]`, so a
# transcript count can tell how often each one fires and whether the next call
# followed it.
#
# Rules, so far:
#   route-release   gh/glab `release create`, a release-workflow dispatch
#                   (`gh workflow run` naming a release workflow or passing a
#                   semver level), and the `gh api` / `glab api` writes that do
#                   either -> /anchor:release
#   route-cr        gh pr create / glab mr create, a CR description write
#                   (`gh pr edit --body*`, `glab mr update --description`), and
#                   the `gh api` / `glab api` writes that do either, GraphQL
#                   included -> /anchor:prepare-review. A title, label,
#                   milestone, base, reviewer, or draft-flag edit passes:
#                   batch edits and /anchor:stack make those, and
#                   prepare-review.sh writes none of them on an existing CR.
#   route-branch    `git checkout -b`, `git switch -c`, or `git branch <name>`
#                   cutting from the local default branch (named, or HEAD while
#                   on it), when a fetch shows that branch behind origin's ->
#                   scripts/stack.sh new, which fetches with --prune,
#                   fast-forwards it, and cuts from origin's tip. Unlike the
#                   rules above this one fetches, so it fires only on a cut it
#                   can show is stale: a current default branch, a cut from
#                   origin/<default> (fresh once fetched), a cut from any other
#                   branch (a stack: /anchor:rebase's concern), a default branch
#                   holding commits origin lacks (work being moved off it), a
#                   command that pulls first, and a failed fetch all pass.
#
# Fails open: input it can't read, or a command it doesn't recognize, exits 0
# with nothing printed, and the call goes on to the normal permission flow.

set -uo pipefail

input=$(cat 2>/dev/null) || exit 0

# Cheap prefilter. Bash is the most frequent tool call there is, so a command
# that can't match leaves before anything else runs.
case "$input" in
  *release* | *workflow* | *dispatches*) ;;
  *pr[[:space:]]* | *mr[[:space:]]* | *pulls* | *merge_requests* | *PullRequest*) ;;
  *git*checkout* | *git*switch* | *git*branch*) ;;
  *) exit 0 ;;
esac

hook_cwd=""
if command -v jq >/dev/null 2>&1; then
  cmd=$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null) || exit 0
  hook_cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || hook_cwd=""
else
  re='"cwd"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
  if [[ "$input" =~ $re ]]; then
    hook_cwd=${BASH_REMATCH[1]}
    hook_cwd=${hook_cwd//"\\\\"/"\\"}
  fi
  # No jq: lift the command string out of the JSON and decode the escapes that
  # matter here, so what follows sees the command as jq would have returned it.
  # An escaped backslash is set aside first, so `\\n` stays a backslash and an n.
  re='"command"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"'
  [[ "$input" =~ $re ]] || exit 0
  cmd=${BASH_REMATCH[1]}
  bs=$'\\' held=$'\x01'
  cmd=${cmd//"$bs$bs"/"$held"}
  cmd=${cmd//"${bs}n"/$'\n'}
  cmd=${cmd//"${bs}t"/$'\t'}
  cmd=${cmd//"$bs\""/\"}
  cmd=${cmd//"$held"/"$bs"}
fi
[[ -n "$cmd" ]] || exit 0

# The body of a heredoc with a quoted delimiter (<<'EOF', <<"EOF", <<\EOF) is
# literal text the shell never runs — a doc being written, a commit message, a
# script handed to an interpreter — and it names these commands often. Drop it,
# so prose that mentions `gh pr create` isn't read as a call to it. An unquoted
# heredoc still expands $(…) and backticks, so its body stays.
heredoc="<<-?[[:space:]]*(['\"]([A-Za-z_][A-Za-z0-9_]*)['\"]|\\\\([A-Za-z_][A-Za-z0-9_]*))"
if [[ "$cmd" == *"<<"* ]]; then
  kept="" delim=""
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -n "$delim" ]]; then
      stripped="${line#"${line%%[!$'\t']*}"}"
      [[ "$stripped" == "$delim" ]] && delim=""
      continue
    fi
    kept+="$line"$'\n'
    if [[ "$line" =~ $heredoc ]]; then
      delim="${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
    fi
  done <<<"$cmd"
  cmd=$kept
fi

# One line, so a segment is everything between two separators. A `\`-continued
# line is still the same command, so it joins with a space first; otherwise the
# fields of a multi-line `gh api` call would fall into a segment of their own.
cmd=${cmd//$'\\\n'/ }
cmd=${cmd//$'\n'/;}

# A command position: the start, after a separator or an opening `(` / `$(`, or
# after a shell keyword that starts a command — then any VAR=value prefixes.
pos='(^|[;&|(`]|\$\(|(^|[[:space:]])(do|then|else|exec|command|env|time))[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
# A segment runs to the next separator outside quotes, so a title like "A & B"
# doesn't end it before the flags after it. Its text is the second-to-last group.
seg='(("[^"]*"|'"'"'[^'"'"']*'"'"'|[^;&|"'"'"'])*)'

# segments <re>: the args of every call the rule matches, in `found`, not only
# the first, so a read or a label edit ahead of a write doesn't let it through.
segments() {
  local rest=$cmd whole
  found=()
  while [[ "$rest" =~ $1 ]]; do
    whole=${BASH_REMATCH[0]}
    found+=("${BASH_REMATCH[${#BASH_REMATCH[@]}-2]}")
    rest=${rest#*"$whole"}
  done
}

# deny_with <reason>: the reason is JSON-escaped, since a branch name or a path
# can carry a quote or a backslash.
deny_with() {
  local reason=$1
  reason=${reason//\\/\\\\}
  reason=${reason//\"/\\\"}
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$reason"
  exit 0
}

# deny <rule> <what> <skill> <how the skill does it>
deny() {
  local rule="$1" what="$2" skill="$3" how="$4" reason
  reason="[anchor:$rule] $what is blocked here; it belongs to $skill. "
  reason+="Invoke that skill (or, if it is already running, take its own step for this): $how "
  reason+="Do not hand this command to the user to run with ! or in their shell; that skips the same gates."
  deny_with "$reason"
}

deny_release() {
  deny route-release "$1" /anchor:release \
    "it establishes the release model, confirms the publish with the user as its own question, and publishes through scripts/release-publish.sh, which this guard allows. An approval of the notes or of the notes commit is not approval to publish."
}

deny_cr() {
  deny route-cr "$1" /anchor:prepare-review \
    "it stops on uncommitted or unpushed work so the description matches the code the branch carries, opens the CR as a draft, composes the project's template and the Review guide, has the user approve the exact text, backs up the description it replaces, and writes through scripts/prepare-review.sh (--open, --write), which this guard allows."
}

# An API call that writes: a non-GET method, or fields without an explicit GET
# (fields make `gh api` / `glab api` POST by default).
api_writes() {
  local args="$1"
  local method='(-X|--method)[[:space:]=]*["'"'"']?(POST|PUT|PATCH)'
  local get='(-X|--method)[[:space:]=]*["'"'"']?GET'
  local fields='(^|[[:space:]])(-f|-F|--field|--raw-field|--input)([[:space:]=]|$)'
  [[ "$args" =~ $method ]] && return 0
  [[ "$args" =~ $get ]] && return 1
  [[ "$args" =~ $fields ]]
}

# gh/glab release create
re="${pos}(gh|glab)[[:space:]]+release[[:space:]]+create([[:space:]]|$)"
[[ "$cmd" =~ $re ]] && deny_release "A raw \`release create\`"

# gh workflow run: only a release workflow. A docs deploy or a lint rerun has no
# skill, and the deny must never name one that can't do the job.
re="${pos}gh[[:space:]]+workflow[[:space:]]+run${seg}"
segments "$re"
for args in ${found[@]+"${found[@]}"}; do
  level="=[\"']?(major|minor|patch)([\"'[:space:]]|\$)"
  if [[ "$args" == *release* || "$args" =~ $level ]]; then
    deny_release "A raw release-workflow dispatch"
  fi
done

# The API spellings of the same two writes. A GET of a release passes.
re="${pos}(gh|glab)[[:space:]]+api${seg}"
segments "$re"
for args in ${found[@]+"${found[@]}"}; do
  releases="/releases([/?\"'[:space:]]|\$)"
  if [[ "$args" =~ $releases || "$args" == */dispatches* ]]; then
    if api_writes "$args"; then
      deny_release "A raw release write through the forge API"
    fi
  fi
done

# gh pr create / glab mr create, and their `new` aliases
re="${pos}(gh[[:space:]]+pr|glab[[:space:]]+mr)[[:space:]]+(create|new)([[:space:]]|$)"
[[ "$cmd" =~ $re ]] && deny_cr "A raw CR create"

# A description edit: gh pr edit --body / -b / --body-file / -F, glab mr update
# --description / -d / --description-file or --fill / -f (rewrites it from the
# commits), and --attach on either (appends to the body). Every other edit flag
# passes.
re="${pos}(gh[[:space:]]+pr[[:space:]]+edit|glab[[:space:]]+mr[[:space:]]+update)${seg}"
segments "$re"
for args in ${found[@]+"${found[@]}"}; do
  body='(^|[[:space:]])(--body|--body-file|-b|-F|--description|--description-file|-d|--attach|--fill|-f)([[:space:]=]|$)'
  # Only the flags count: a title or a label that mentions `-f` is a value.
  flags=$args quoted="(\"[^\"]*\"|'[^']*')"
  while [[ "$flags" =~ $quoted ]]; do flags=${flags/"${BASH_REMATCH[0]}"/Q}; done
  [[ "$flags" =~ $body ]] && deny_cr "A raw CR description write"
done

# The API spellings. A create is a write to the collection (`…/pulls`,
# `…/merge_requests`); a description edit is a write to one CR carrying a
# `body` / `description` field. Its notes, discussions, blocks, and reviews are
# paths below the CR and pass here.
re="${pos}(gh|glab)[[:space:]]+api${seg}"
segments "$re"
for args in ${found[@]+"${found[@]}"}; do
  end="([?\"'[:space:]]|\$)"
  collection="/(pulls|merge_requests)${end}"
  item="/(pulls|merge_requests)/[^/?\"'[:space:]]+${end}"
  descfield="(^|[[:space:]=\"'])(body|description)="
  if api_writes "$args"; then
    [[ "$args" =~ $collection ]] && deny_cr "A raw CR create through the forge API"
    [[ "$args" =~ $item && "$args" =~ $descfield ]] && deny_cr "A raw CR description write through the forge API"
  fi
  # GraphQL: always a POST, so the mutation names the write. Matched up to its
  # argument list, since updatePullRequestReview and …ReviewComment edit a
  # review, not the description.
  if [[ "$args" == *graphql* ]]; then
    create_m='createPullRequest[[:space:]]*\(' update_m='updatePullRequest[[:space:]]*\('
    [[ "$args" =~ $create_m ]] && deny_cr "A raw CR create through GraphQL"
    [[ "$args" =~ $update_m && "$args" =~ (^|[^A-Za-z])body[[:space:]]*: ]] \
      && deny_cr "A raw CR description write through GraphQL"
  fi
done

# --- route-branch ---------------------------------------------------------------

# branch_cut <git args>: whether the call cuts a new branch, and from where. Sets
# cut_dir (`-C`, else empty), cut_name, cut_start (empty: HEAD). Returns 1 for
# anything else, a checkout or switch without a create flag, `--orphan`, or a
# `git branch` carrying any flag beyond the tracking ones.
branch_cut() {
  local -a w
  local i=0 n sub="" tok create=0 kind
  read -r -a w <<<"$1"
  for i in "${!w[@]}"; do w[i]=${w[i]//[\"\']/}; done
  n=${#w[@]} i=0
  cut_dir="" cut_name="" cut_start=""
  while (( i < n )); do
    case "${w[i]}" in
      -C) cut_dir=${w[i+1]:-}; i=$((i + 2)) ;;
      -c|--git-dir|--work-tree|--namespace) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) sub=${w[i]}; i=$((i + 1)); break ;;
    esac
  done
  case "$sub" in
    checkout) kind=co ;;
    switch)   kind=sw ;;
    branch)   kind=br; create=1 ;;
    *) return 1 ;;
  esac
  while (( i < n )); do
    tok=${w[i]}
    case "$kind:$tok" in
      co:-b|co:-B|sw:-c|sw:-C|sw:--create|sw:--force-create)
        create=1; cut_name=${w[i+1]:-}; i=$((i + 2)); continue ;;
      *:--orphan|*:--orphan=*|*:--detach|*:-d) return 1 ;;
      *:--) i=$((i + 1)); continue ;;
      *:-t|*:--track|*:--track=*|*:--no-track|*:-q|*:--quiet) i=$((i + 1)); continue ;;
      br:-*) return 1 ;;
      *:-*) i=$((i + 1)); continue ;;
    esac
    if [[ "$kind" == br && -z "$cut_name" ]]; then
      cut_name=$tok
    elif [[ -z "$cut_start" ]]; then
      cut_start=$tok
    fi
    i=$((i + 1))
  done
  [[ $create -eq 1 && -n "$cut_name" ]]
}

# A command that pulls is catching up on its own, ahead of whatever it cuts.
pulls="${pos}git[[:space:]]+([^;&|]*[[:space:]])?pull([[:space:]]|$)"
re="${pos}git[[:space:]]+${seg}"
if [[ ! "$cmd" =~ $pulls ]]; then
  segments "$re"
  for args in ${found[@]+"${found[@]}"}; do
    branch_cut "$args" || continue
    [[ "$cut_name$cut_start$cut_dir" != *'$'* && "$cut_name$cut_start$cut_dir" != *'`'* ]] || continue
    dir=${hook_cwd:-.}
    if [[ -n "$cut_dir" ]]; then
      [[ "$cut_dir" == /* ]] && dir=$cut_dir || dir="$dir/$cut_dir"
    fi
    g() { git -C "$dir" "$@"; }
    g rev-parse --is-inside-work-tree >/dev/null 2>&1 || continue
    g remote get-url origin >/dev/null 2>&1 || continue
    def=$(g symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null) || def=""
    def=${def#origin/}
    if [[ -z "$def" ]]; then
      for b in main master; do
        g rev-parse --verify --quiet "refs/remotes/origin/$b" >/dev/null && { def=$b; break; }
      done
    fi
    [[ -n "$def" ]] || continue
    head=$(g symbolic-ref --quiet --short HEAD 2>/dev/null) || head=""
    case "$cut_start" in
      ""|HEAD|@) [[ "$head" == "$def" ]] || continue; from=local ;;
      "$def"|"refs/heads/$def") from=local ;;
      "origin/$def"|"refs/remotes/origin/$def") from=origin ;;
      *) continue ;;
    esac
    # Fresh, or as fresh as origin can be reached; a fetch that fails passes.
    GIT_TERMINAL_PROMPT=0 g fetch --quiet --prune origin >/dev/null 2>&1 || continue
    [[ "$from" == local ]] || continue
    behind=$(g rev-list --count "refs/heads/$def..refs/remotes/origin/$def" 2>/dev/null) || continue
    [[ "$behind" -gt 0 ]] || continue
    # Commits origin lacks are the user's work leaving the default branch
    # (prepare-review moves them with `git switch -c`); catching up can't
    # fast-forward them, so there is nothing to route.
    ahead=$(g rev-list --count "refs/remotes/origin/$def..refs/heads/$def" 2>/dev/null) || continue
    [[ "$ahead" -eq 0 ]] || continue

    root=${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
    flag=""
    [[ "$head" == "$def" ]] || flag=" --from-default"
    [[ -z "$cut_dir" ]] || flag+=" --repo $dir"
    [[ "$behind" -eq 1 ]] && commits="1 commit" || commits="$behind commits"
    reason="[anchor:route-branch] \`$def\` is $commits behind origin/$def, so \`$cut_name\` would start on a stale base and need a rebase before review. "
    reason+="Cut it with \`bash \"$root/scripts/stack.sh\" new $cut_name$flag\` instead: it fetches with --prune, fast-forwards $def, and cuts the branch from origin's tip, carrying uncommitted changes with it. "
    reason+="/anchor:stack runs the same script. Do not hand the raw command to the user to run with ! or in their shell; that skips the same catch-up."
    deny_with "$reason"
  done
fi

exit 0
