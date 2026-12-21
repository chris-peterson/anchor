#!/usr/bin/env bash
# Set a change request's ordering dependency on the forge, and announce it.
#
# When a CR must land after another one, /anchor:prepare-review sets the order
# on the forge where the forge holds one, and writes it into the description
# (`Depends on !<iid>`) only where it doesn't (PREPARE-12). On GitLab that's a
# merge request dependency, so the forge refuses the merge until the
# predecessor lands. This is that link.
#
# Why a script (not skill prose): the call, the status ladder the skill degrades
# on, and the announcement are all deterministic. Setting the link here is what
# ties the announcement to it, so a run can't set a dependency a subscriber never
# hears about (EVENTS-20). The link lands after the `cr.created` that
# prepare-review.sh announced when it opened the CR, and a subscriber that read
# the CR on that announcement read it without the dependency, so `cr.updated`
# follows a link even on a CR the same run just opened.
#
# GitLab sets the dependency with `POST …/merge_requests/<iid>/blocks`
# (Premium/Ultimate, GitLab ≥ 17.5), naming the predecessor by its global `id`
# as `blocking_merge_request_id`: read from the predecessor's own record, so one
# in another project needs no `blocking_project_id`. The `iid` form
# (`blocking_merge_request_iid`) returned 404 on a GitLab 19.4 Premium instance
# whose API sets the same link by `id` (#201). The status is the answer, so
# nothing is pre-probed (the forge cookbook's "Linking an ordering dependency
# between CRs"):
#
#   201 linked           the forge now blocks the merge until the predecessor merges
#   409 already-linked   it already did; nothing changed, so nothing is announced
#   404 no-api           the instance predates the API, which only a 404 from
#                        `GET …/merge_requests/<iid>/blocks` as well says; a 404
#                        from the POST alone is a request the API refused, and
#                        is an `error`
#   403 refused          not Premium/Ultimate, or no permission
#
# GitHub has no dependency between pull requests, so there every predecessor is
# `not-supported` and no forge call is made. The ordering there is the stack
# (scripts/stack.sh link), or outside one the description's `Depends on #<num>`
# line.
#
# A predecessor is named by its iid (`12` or `!12`) in this project, or by its
# full reference (`group/project!12`) or web address in another one.
#
# Output lines (KEY=value, read from stdout):
#   RESOLVED_VIA=<repo|cwd>
#   FORGE=<github|gitlab>
#   CR_URL=<web url>             the dependent CR, as the forge reports it (GitLab)
#   DEPENDENCY=<predecessor> <linked|already-linked|no-api|refused|not-supported|error>
#                                one line per --on, in the order given
#   DEPENDENCY_ENFORCED=<1|0>    1 when the forge holds every predecessor's link
#
# A `linked` predecessor is followed by one `cr.updated` announcement for the
# CR, however many were linked. Nothing else announces.
#
# On a failure it prints DEPENDENCY_ERROR=<message> on stderr: 64 a usage error,
# 70 a forge failure. A predecessor that fails with a status outside the ladder
# is reported `error` and the rest are still tried, so a link that did land is
# still announced before the run exits 70.
#
# Usage:
#   cr-dependency.sh --cr <iid> --on <predecessor> [--on <predecessor>…]
#                    [--forge github|gitlab] [--repo <path>]

set -euo pipefail

# shellcheck source=lib/resolve-context.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/resolve-context.sh"
# shellcheck source=lib/forge-cli.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/forge-cli.sh"
# shellcheck source=lib/forge-url.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/forge-url.sh"

CTX_REPO=""
forge=""
cr=""
preds=()

usage() { echo "DEPENDENCY_ERROR=$1" >&2; exit 64; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cr)    [[ -n "${2:-}" ]] || usage "--cr needs the dependent CR's iid"
             cr="$2"; shift 2 ;;
    --on)    [[ -n "${2:-}" ]] || usage "--on needs a predecessor"
             preds+=("$2"); shift 2 ;;
    --forge) forge="${2:-}"; shift 2 ;;
    --repo)  [[ -n "${2:-}" ]] || usage "--repo needs a path"
             CTX_REPO="$2"; shift 2 ;;
    *) usage "unrecognized argument: $1" ;;
  esac
done

[[ "$cr" =~ ^!?[0-9]+$ ]] || usage "--cr must be the dependent CR's iid, got: ${cr:-<empty>}"
cr="${cr#!}"
[[ ${#preds[@]} -gt 0 ]] || usage "name at least one predecessor with --on"
case "$forge" in
  github|gitlab|"") ;;
  *) usage "--forge must be github or gitlab, got: $forge" ;;
esac

# Split a predecessor into the project it lives in (empty: this one) and its
# iid, into pred_path and pred_iid. Returns 1 on a form it doesn't know.
parse_predecessor() {
  local ref="$1"
  pred_path="" pred_iid=""
  if [[ "$ref" =~ ^!?([0-9]+)$ ]]; then
    pred_iid="${BASH_REMATCH[1]}"
  elif [[ "$ref" =~ ^https?://[^/]+/(.+)/-/merge_requests/([0-9]+)([/?#].*)?$ ]]; then
    pred_path="${BASH_REMATCH[1]}"; pred_iid="${BASH_REMATCH[2]}"
  elif [[ "$ref" =~ ^([^[:space:]!]+/[^[:space:]!]+)!([0-9]+)$ ]]; then
    pred_path="${BASH_REMATCH[1]}"; pred_iid="${BASH_REMATCH[2]}"
  else
    return 1
  fi
}

for ref in "${preds[@]}"; do
  parse_predecessor "$ref" \
    || usage "--on takes an iid, group/project!<iid>, or a merge request URL, got: $ref"
done

ctx_resolve_repo

if [[ -z "$forge" ]]; then
  forge=$(anchor_forge_of_origin)
  [[ "$forge" != none ]] || usage "origin is neither GitHub nor GitLab; pass --forge"
fi

echo "RESOLVED_VIA=$RESOLVED_VIA"
echo "FORGE=$forge"

if [[ "$forge" == github ]]; then
  for ref in "${preds[@]}"; do echo "DEPENDENCY=$ref not-supported"; done
  echo "DEPENDENCY_ENFORCED=0"
  exit 0
fi

# The HTTP status `glab api` reports for a failed call (`glab: … (HTTP 404)`),
# or nothing when the failure never reached the forge.
http_status() { grep -oE '\(HTTP [0-9]{3}\)' <<<"$1" | grep -oE '[0-9]{3}' | tail -n 1 || true; }
one_line()    { tr '\n' ' ' <<<"$1" | sed 's/[[:space:]]*$//'; }

# The dependent CR, read first: its address and title are what the announcement
# carries, and an iid that names no MR here fails now rather than as a 404 the
# ladder would read as an instance without the API.
if ! view=$(anchor_forge glab api "projects/:fullpath/merge_requests/$cr"); then
  echo "DEPENDENCY_ERROR=could not read merge request !$cr: $(one_line "$view")" >&2
  exit 70
fi
if ! fields=$(jq -r '.web_url // "", .title // ""' <<<"$view" 2>/dev/null); then
  echo "DEPENDENCY_ERROR=could not parse merge request !$cr: $(one_line "$view")" >&2
  exit 70
fi
cr_url=$(sed -n 1p <<<"$fields")
cr_title=$(sed -n 2p <<<"$fields")
[[ -n "$cr_url" ]] || { echo "DEPENDENCY_ERROR=merge request !$cr came back without a web_url" >&2; exit 70; }
echo "CR_URL=$cr_url"

# Whether the instance has the dependency API at all, asked only once a POST came
# back 404: listing what the CR waits on 404s only where the route doesn't
# exist, since the CR itself was just read. Asked once per run.
blocks_api=""
has_blocks_api() {
  if [[ -z "$blocks_api" ]]; then
    local listing
    if listing=$(anchor_forge glab api "projects/:fullpath/merge_requests/$cr/blocks") \
       || [[ "$(http_status "$listing")" != 404 ]]; then
      blocks_api=yes
    else
      blocks_api=no
    fi
  fi
  [[ "$blocks_api" == yes ]]
}

linked=0 enforced=1 failed=0
for ref in "${preds[@]}"; do
  parse_predecessor "$ref"
  # The predecessor's global id, from its own project's record: `:fullpath` is
  # this checkout's project, and another project is addressed by its path.
  project=":fullpath"
  [[ -z "$pred_path" ]] || project="${pred_path//\//%2F}"
  if ! pred=$(anchor_forge glab api "projects/$project/merge_requests/$pred_iid") \
     || ! pred_id=$(jq -r '.id // empty' <<<"$pred" 2>/dev/null) \
     || [[ -z "$pred_id" ]]; then
    echo "DEPENDENCY_ERROR=could not read predecessor $ref: $(one_line "$pred")" >&2
    echo "DEPENDENCY=$ref error"
    enforced=0 failed=1
    continue
  fi

  if out=$(anchor_forge glab api -X POST "projects/:fullpath/merge_requests/$cr/blocks" \
             -F "blocking_merge_request_id=$pred_id"); then
    result=linked
  else
    case "$(http_status "$out")" in
      409) result=already-linked ;;
      404) if has_blocks_api; then
             result=error
             echo "DEPENDENCY_ERROR=GitLab answered 404 to making !$cr depend on $ref (id $pred_id), though its dependency API answers: $(one_line "$out")" >&2
           else
             result=no-api
           fi ;;
      403) result=refused ;;
      *)   result=error
           echo "DEPENDENCY_ERROR=could not make !$cr depend on $ref: $(one_line "$out")" >&2 ;;
    esac
  fi
  echo "DEPENDENCY=$ref $result"
  case "$result" in
    linked)         linked=$((linked + 1)) ;;
    already-linked) ;;
    error)          enforced=0 failed=1 ;;
    *)              enforced=0 ;;
  esac
done

echo "DEPENDENCY_ENFORCED=$enforced"

# One announcement for the CR, after its links landed, however many did.
if [[ "$linked" -gt 0 ]]; then
  "$(dirname "${BASH_SOURCE[0]}")/announce.sh" cr.updated "uri=$cr_url" "title=$cr_title"
fi

[[ "$failed" -eq 0 ]] || exit 70
exit 0
