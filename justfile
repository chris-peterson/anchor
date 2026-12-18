# shipyard runs from its git ref, with no checkout and no install. CI is the
# writer for what lands; these recipes are for seeing the projection first.
shipyard := "uvx --from 'git+https://github.com/chris-peterson/shipyard@v2' shipyard"

# What this is, and every recipe there is
[private]
default:
    @echo ""
    @echo "  anchor: the Claude Code plugin for the code-change lifecycle, on GitHub and GitLab"
    @echo ""
    @echo "  Changed something?   just test       every suite this platform runs"
    @echo "  Changed a source?    just generate   project it into the generated files"
    @echo ""
    @just --list --unsorted --list-heading '' --list-prefix '    '
    @echo ""
    @echo "  Agent instructions for working on the plugin are in AGENTS.md."

# run every test suite that declares this platform (test.yml runs the same script)
[group('check a change')]
test:
    bash tests/run-all.sh

# check the installed gh and glab against real CRs (check-forge-cli-contract.yml runs it daily)
[group('check a change')]
test-contract *forges:
    bash tests/check-forge-cli-contract.sh {{forges}}

# lint the shell scripts (mirrors the lint.yml CI job)
[group('check a change')]
lint:
    shellcheck hooks/*.sh scripts/*.sh scripts/review/*.sh scripts/review/modes/*.sh scripts/review/tools/*.sh scripts/review/hosts/*.sh tests/*.sh

# project source into the generated artifacts (plugin.json, hooks.json, describe, docs)
[group('see the projection')]
generate:
    {{shipyard}} generate

# regenerate the artifacts and list what the projection job would commit
[group('see the projection')]
check-generated:
    {{shipyard}} generate
    git --no-pager diff --stat

# render the docsify docs site and serve it locally
[group('see the projection')]
docs:
    {{shipyard}} build-docs
    docsify serve docs --open

# store a read-only gitlab.com token as the contract check's GITLAB_CONTRACT_TOKEN secret
[group('one-time setup')]
set-gitlab-token-for-ci-tests:
    #!/usr/bin/env bash
    set -euo pipefail
    api=https://gitlab.com/api/v4
    echo "Create a read-only gitlab.com token (fine-grained, or legacy with only read_api):"
    echo "  https://gitlab.com/-/user_settings/personal_access_tokens"
    read -rsp "Paste it (input hidden): " token
    echo
    # the header goes in on stdin, so the token never appears in a process listing
    status() { curl -sS -o /dev/null -w '%{http_code}' -H @- "$api/$1" <<<"PRIVATE-TOKEN: $token" || true; }
    # the reads tests/check-forge-cli-contract.sh makes only with a token
    failed=()
    for read in user "projects/gitlab-org%2Fcli/merge_requests/4798/discussions?per_page=1" \
                "projects/gitlab-org%2Fcli/milestones?per_page=1"; do
      code=$(status "$read")
      [[ "$code" == 200 ]] || failed+=("$read ($code)")
    done
    if ((${#failed[@]})); then
      echo "The check makes these reads, and gitlab.com refused them with that token:" >&2
      printf '  %s\n' "${failed[@]}" >&2
      exit 1
    fi
    # A legacy token reports its scopes here, so one that can write is refused. A
    # fine-grained token isn't answered, and carries what it was created with.
    if self=$(curl -fsS -H @- "$api/personal_access_tokens/self" <<<"PRIVATE-TOKEN: $token" 2>/dev/null); then
      extra=$(jq -r '[.scopes[] | select(. != "read_api" and . != "read_user")] | join(", ")' <<<"$self")
      if [[ -n "$extra" ]]; then
        echo "That token also carries $extra; the check needs read access alone. Not stored." >&2
        exit 1
      fi
    fi
    # origin names the repo whose workflow reads the secret; a fork remote beside it
    # would otherwise make gh ask which one
    repo=$(git remote get-url origin | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')
    printf '%s' "$token" | gh secret set GITLAB_CONTRACT_TOKEN -R "$repo"
    echo "Stored GITLAB_CONTRACT_TOKEN on $repo"
