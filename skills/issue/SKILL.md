---
name: issue
description: File a new forge issue or epic (or update an existing one) that leads with WHY the work is needed, or review edits to several as one batch. Use when filing, creating, drafting, or updating an issue, ticket, or epic, or editing several at once (retitle, relabel, close, rewrite bodies). To find, browse, or pick which issue to work on next, use the `backlog` skill instead.
---

# Issue

File a new issue whose job is to convey *why* the work is needed and *how* the author intends to approach it — written for a reader who has never seen this part of the system. This is the authoring counterpart to the `backlog` skill: `issue` *drafts and writes* issues (a new one, an update to a known one, or a batch of edits across several), while `backlog` *surveys what is already filed* to find the next thing to work on. An issue describes work **to be done**, so unlike `commit` and `prepare-review` there is no diff to read from: the raw material is the author's intent, gathered up front.

**Don't narrate your work.** Every step below is an operating instruction, not a script to read aloud — follow the execute-quietly discipline: `${CLAUDE_PLUGIN_ROOT}/guides/execute-quietly.md`. For this skill, the only things worth surfacing are a question you need answered, the review's manifest, and the final URL.

Issue = a GitHub issue or a GitLab issue. Pick the forge tool by the `origin` remote. An epic takes the same steps, with the differences in **When it's an epic**.

```mermaid
%%{ init: { 'look': 'handDrawn' } }%%
flowchart TD
    Start(["/issue"]) --> Mode{Issue ref given?}

    subgraph "Step 1: Resolve the issue"
        Mode -->|Yes| Update["Update: fetch the issue as baseline"]
        Mode -->|No| Create["Create: new issue"]
    end

    subgraph "Step 2: Gather intent"
        Update --> Why["Ask the WHY + consumer + acceptance"]
        Create --> Why
    end

    subgraph "Step 3: Guard against duplicates"
        Why --> FromCreate{Creating a new issue?}
        FromCreate -->|Yes, unsure| Check["Offer /backlog to check for a match"]
        Check --> Match{Already tracked?}
        Match -->|Yes| Reuse["Switch to update: fetch it as baseline"]
    end

    subgraph "Step 4: Draft"
        Tmpl["Honor forge template + anchor.* config"]
        Tmpl --> Draft["Draft title + body"]
    end

    FromCreate -->|No, or new| Tmpl
    Match -->|No, file new| Tmpl
    Reuse --> Tmpl

    subgraph "Step 5: Classify"
        Draft --> Meta["Read the repo's labels + open milestones"]
        Meta --> Fit{One clear fit?}
        Fit -->|Several, or none obvious| Choose["Ask the author"]
    end

    subgraph "Step 6: Review and write"
        Fit -->|Yes| Review["Open the review"]
        Choose --> Review
        Review -->|approved| Forge(["Create / update issue"])
        Review -->|changes-requested| Draft
        Review -->|didn't grade it| Ask{Unreviewed?}
        Ask -->|Write anyway| Forge
        Ask -->|Copy| CopyOnly(["Print for paste"])
    end
```

## Target repo

By default this operates on the repo backing the working directory — pick the forge from its `origin` remote (`gh` for GitHub, `glab` for GitLab). But an issue is often filed *against a different repo* than the one you're sitting in ("file this against `payments-api`", "open an issue in `customer-svc`"). Don't guess from cwd or improvise a `-R` from a half-remembered slug — resolve the name:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/resolve-target.sh" <name>
```

Act on `TARGET_VIA`:

- **`cwd`** — no match (`TARGET_NOTE` separates "no repo by that name" from "no authenticated forge to ask"). Fall back to the cwd `origin`. If the user clearly meant a repo that *didn't* resolve, say so rather than silently filing against the cwd repo.
- **`ambiguous`** — `TARGET_CANDIDATES` holds the matches as `[{key,url,local}]`. Present them with `AskUserQuestion` and let the user pick; proceed with the chosen entry.
- **`resolved`** — exactly one match. Use the emitted fields for every forge call below:
  - `TARGET_FORGE` picks the CLI (`gh` / `glab`).
  - **GitHub:** add `-R <TARGET_PROJECT>` to the `gh issue …` calls.
  - **GitLab:** the create/update use `glab api projects/:fullpath/…`, but `:fullpath` resolves from the *cwd* git dir — substitute the URL-encoded `TARGET_PROJECT` for `:fullpath` and add `--hostname <TARGET_HOST>` (required for self-hosted, harmless elsewhere).
  - `TARGET_LOCAL` — the checkout, set when the target is the repo you're standing in. Only the template step needs it; create/update are pure-remote and work without it (the common case for a repo you named from elsewhere).

## When it's an epic

An epic is an issue on GitHub and an object of its own, belonging to a group, on GitLab. It is one when the user says so, or when the reference does:

- **GitLab:** a `/groups/<group>/-/epics/<iid>` or `/groups/<group>/-/work_items/<iid>` URL, or `<group>&<iid>`. A bare `&<iid>` is in the group the target project sits in.
- **GitHub:** an issue whose type is `Epic` (`issueType.name` in the Step 1 fetch, in any case).

Call it an epic everywhere the user reads: the manifest, the questions, the report. Pass `--artifact epic` to both `review-diff.sh` calls in Step 6, which names the file `<ref>.epic.md`, or `<where>.new-epic.md` for a new one. Shape the body by the "Epics" section of `${CLAUDE_PLUGIN_ROOT}/templates/issue-description.md`.

**On GitHub** nothing else changes but the type on a create: add `--type <name>` where the repo's issue types include an epic. Where they don't, say so and ask whether to file it as a plain issue, which can still hold sub-issues.

**On GitLab** these steps change, with every call in the forge cookbook's "Epics (GitLab)":

- **Target repo:** the target is the group. Take it from the reference, or ask which group on a create that names none. Don't run `resolve-target.sh`, which finds projects. The host is the URL's, else `origin`'s.
- **Step 1:** fetch the epic as `<current-json>`, and compose with `--no-milestone`.
- **Step 3:** the `backlog` skill lists only epics tied to the user or their issues. On a create, list the group's open epics with the cookbook's call and offer any that overlaps.
- **Step 4:** an epic's template is the group's rather than the checkout's. Look for one with the cookbook's calls, and compose into it as you would a project's.
- **Step 5:** skip `forge-triage.sh`, since whoever can write an epic can label it. Labels come from the group's set. Leave the milestone and assignee alone: the API used here can't set either. Where the user asks for one, say to set it on the epic's page.
- **Step 6:** `<ref>` is `<group>&<iid>`, `<group>` being the last segment of the group's path: `--name '<group>&<iid>' --title '<group>&<iid>: <title>' --detail group=<group path>`, and `--name '<group>'` on a create. Pass `--no-milestone` to every `issue-draft.sh` call. The manifest's first line is `New [`<group path>` epic](<group url>/-/epics)` or `Update [`<group>&<iid>`](<web_url>)`, and its metadata line is the labels alone. Back up with `--kind epic --group <group path>`. A create assigns nobody and announces nothing.
- **Local images:** GitLab's API uploads files to projects only. Where the body embeds one, stop before the review and ask for a hosted URL.

## Several issues at once

When the request covers two or more issues (filing one per plugin, relabelling a
set, closing the ones a release finished, rewriting several bodies), run the steps
below for each issue, then review them as one batch in revdiff instead of
presenting them in chat. Follow `${CLAUDE_PLUGIN_ROOT}/guides/batch-review.md`,
with this skill's items in `${CLAUDE_PLUGIN_ROOT}/templates/batch-items.md`:

- **Issue** items, one per issue, and **Epic** items, one per GitLab epic. Labels are replaced only where the request
  asked for it; otherwise the Step 5 add-only rule holds.
- **Change request** items, for an open CR the request moves with its issues
  (onto a milestone, a label).
- **Milestone** items, where the request plans a release: the milestones it
  creates, and the title, due date, description, or state of the ones already
  open. They publish before the issues.
- **Notes**: only where an edit rests on something the reviewer would have to
  look up, such as the thread or commit that settled it.

Gather intent (Step 2) once for the batch where the issues share it, and ask per
issue only where they don't. Step 6's single-issue review doesn't apply: the
batch review is the gate.

## Step 1: Resolve the issue

Pick the forge per **Target repo** above (`gh` for GitHub, `glab` for GitLab).

- **An issue URL or number was provided** → **update** that issue. Pull it as it stands now, title, labels, and milestone over its body, into a temp file (`$(mktemp -u /tmp/issue-current.XXXXXX).md`), the same shape the draft takes in Step 6, so the review diffs the whole issue and not only its body:

  ```bash
  # GitHub
  gh issue view <num> --json title,body,labels,milestone,issueType > <current-json>   # an older gh has no issueType: leave it out
  ```

  ```bash
  # GitLab
  glab issue view <iid> --output json > <current-json>
  ```

  ```bash
  bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-draft.sh" compose --from-json <current-json> > <current-path>
  ```

  `<current-json>` takes a temp path of its own (`$(mktemp -u /tmp/issue-current.XXXXXX).json`).

- **No issue reference** → **create** a new issue.

## Step 2: Gather intent before drafting

There is no diff to mine, so the author's answers *are* the issue. Ask for what's missing — don't draft around a gap:

- **Why** — what problem this solves or what need it serves, and why it matters now.
- **Consumer** — who is the primary caller or consumer of the change?
- **Acceptance** — what does "done" look like? Concrete criteria or scenarios. These are the author's to state, and you never write them from the why and the approach alone: criteria you derived read as the author's commitment to whoever picks the issue up. Ask, even when everything else is in hand. Where the author asks you to propose some, draft them and say in the review's manifest that the criteria are your proposal.
- **Approach** *(if the author has one in mind)* — the intended plan and any key design decisions. If they don't yet, the issue can be a problem statement without a proposed approach; don't invent one.

Wait for answers before drafting. If the only open item is the WHY, ask:

> **What problem does this solve, and why does it matter?** A sentence or two is enough — and who's the primary consumer of the change?

## Step 3: Guard against duplicates

This step runs only on the **create** path — skip it when updating a known issue. A duplicate issue splits the discussion, so before drafting a brand-new issue, make sure one doesn't already cover this need.

Finding and picking issues is the `backlog` skill's job — don't re-implement a forge search here. If it's unclear whether this need is already tracked, say so and offer to run `backlog` (scoped to a keyword or two distilled from the intent — the subject of the work, not the WHY prose) to survey open and closed issues first. If the user already knows it's new, or a quick look turns up nothing that genuinely overlaps, continue to Step 4 without further comment.

If it turns out the need *is* already tracked, this is an update, not a new issue: take that issue's number and switch to the update path — fetch it as the baseline (the Step 1 fetch), then draft against it.

## Step 4: Draft the issue

### Honor an existing forge template

Before drafting, check whether the project ships an issue template. This reads the repo's files, so it needs a **local checkout** — look under `TARGET_LOCAL` when a target resolved one (`ls <TARGET_LOCAL>/.gitlab/issue_templates/*.md`). When the target is remote-only (`TARGET_LOCAL` empty), skip template detection and note that a project template, if the repo has one, wasn't applied — don't block the issue on a checkout you don't have.

- **GitLab:** `.gitlab/issue_templates/*.md` (respect the configured default if more than one)
- **GitHub:** `.github/ISSUE_TEMPLATE/*.md`, or the legacy `.github/ISSUE_TEMPLATE.md`. A `.yml` **issue form** is a structured format — don't compose prose into it; surface it and let the author fill it in the web UI.

If a template exists, it's the team's required scaffolding — **compose into it, don't replace it.** Fill the sections it defines, preserve its checklists and headings verbatim, and **strip any "delete before publishing" instruction block** after following its guidance. On a structure conflict the team template wins. The composition rules live in the "Honoring a project's forge template" section of `${CLAUDE_PLUGIN_ROOT}/templates/issue-description.md`.

### Honor `anchor.*` config

Read the project + global `anchor.*` keys once:

```bash
git config --get-regexp '^anchor\.' 2>/dev/null
```

`--get-regexp` lowercases the section and the setting (`anchor.cr.templateRepo` comes back as `anchor.cr.templaterepo`) and leaves the qualifier as written; match the first two case-insensitively and the qualifier exactly. Apply the keys relevant to an issue; absent keys keep `anchor`'s defaults — never invent a value:

- **`anchor.workTrackerBaseUri`** — when the author mentions a ticket (a full tracker URL, or a bare id), link it in the Context section: use a full URL as-is, or build `<base-uri><id>` from a bare id. No mention, no link.
- **`anchor.issue.rules`** — an extra standing rule layered onto every issue (the escape hatch for anything without a dedicated key).
- **`anchor.issue.verbosity`** — an integer 1–100 setting where the issue body sits between brevity and thoroughness. **Unset behaves as `75`** — the highest of `anchor`'s four verbosity defaults, which descend as the audience widens (issue `75` → commit `50` → CR `25` → release `10`). An issue's audience is the few people who'll do the work, and background that would pad a release note saves them a conversation here. **It is not a word budget** — nothing is counted or truncated. Clamp an out-of-range or non-integer value into the 1–100 band and say so once rather than failing the draft.

  **It abbreviates sections; it never removes one.** Which sections an issue has is the template's call — `anchor`'s own shape, or the team's when the project ships one — and a section that earns its place is present at every setting. Work down this order and stop where the draft balances where the setting asks: callouts and asides → the Proposed approach's explanation, down to its load-bearing decisions → Considerations, down to one sentence per concern → Context's second paragraph, then the first down to its *why* sentence. **Acceptance criteria are never abbreviated at any setting**: they state what done means, so they're the issue's floor the way deep links are a CR description's. A low setting buys fewer words, not louder ones.

`anchor.reviewBudgetMins` does not apply to issues. See `${CLAUDE_PLUGIN_ROOT}/guides/configuring.md` for the full key set.

### Body structure

Draft a concise imperative **title** (under 72 characters), then the body following the section template in `${CLAUDE_PLUGIN_ROOT}/templates/issue-description.md`: **Context**, **Proposed approach**, **Acceptance criteria**, and **Considerations** *(optional)*. The template owns the *shape*; the discipline below owns the *technique*.

- **Lead with why, write for the unfamiliar reader** — the same ELI5 audience assumption `prepare-review` uses. Establish the system/business context in a sentence or two before the detail.
- **Keep the approach about the plan, not the code** — what's being built and why the load-bearing decisions were made, not how every class is wired.
- **Define unfamiliar terms with short callouts** (`> **Term?** …`), sparingly and only where a newcomer would be lost.
- **Diagram only when it carries shape prose hides** — `anchor`'s mermaid conventions (hand-drawn look, no `\n`/`<br>` in labels).
- **Same "what to avoid" discipline as a CR description** — no loaded framing (`${CLAUDE_PLUGIN_ROOT}/guides/loaded-framing.md`), no drift artifacts, no leaked deliberation, nothing the reader can already see.
- **Watch the rendering gotchas** — the body is pasted into a markdown renderer; the bundled `${CLAUDE_PLUGIN_ROOT}/guides/markdown-gotchas.md` lists the traps (character escaping, nested fences, mermaid, `<details>`, tables in lists).

## Step 5: Labels and milestone

**First, whether the metadata is yours to set.** Anyone who can see a project can file an issue in it, but only someone with triage access can set its assignee, labels, or milestone, and `gh` fails a create over a refused assignee after the issue already exists. Ask once, retargeted per **Target repo** (`--forge <TARGET_FORGE> --project <TARGET_PROJECT> --host <TARGET_HOST>`):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/forge-triage.sh"
```

`CAN_TRIAGE=0` → skip the rest of this step. The issue is filed with no assignee, label, or milestone, and the metadata line in Step 6 says `Labels: none · Milestone: none (no triage access to <project>; a maintainer sets these)`, so the author approves it knowing. `1` or `unknown` → carry on below.

An issue lands in someone's triage queue, so its metadata is part of filing it. Read what the project actually defines rather than naming a label from memory — an invented name is how a repo ends up with `bugfix` sitting next to `bug`. The listing calls for both forges are in the bundled forge cookbook (`${CLAUDE_PLUGIN_ROOT}/guides/forge-cookbook.md`), section "Labels and milestones".

Both listings are pure-remote, so a resolved target needs no checkout — retarget per **Target repo**: `-R <TARGET_PROJECT>` on `gh label list` and `TARGET_PROJECT` substituted for `{owner}/{repo}` in the `gh api` path; `-R <TARGET_URL>` on `glab label list`, `--project <TARGET_PROJECT>` on `glab milestone list`, `--hostname <TARGET_HOST>` on both.

**Labels.** The descriptions the repo ships on its labels are the triage taxonomy — match the issue against them and apply every label that plainly fits. Two cases go to the user with `AskUserQuestion` rather than being decided for them: several labels are plausible and choosing between them is a judgment about the work (`bug` vs `enhancement` for behavior someone considers wrong), or nothing in the set fits an issue a reader would expect to be labelled. No label is a legitimate answer to either.

**Milestone.** Only the open ones (GitLab: `active`) are candidates. Attach one where exactly one plausibly fits — the release the work has to ship in, or the milestone whose theme this work is part of. Where two or more fit, ask; where the repo has no open milestone, or none relates to this work, attach none and don't raise it.

**On the update path, add only.** What the issue already carries is in the Step 1 fetch; treat it as settled: propose a label the issue is missing, and a milestone only where it has none. Replacing or removing what someone already triaged is something the user asks for.

## Step 6: Review and write

The review is of the whole issue, so the draft is one file: the title and the Step 5 labels and milestone as front matter, then the body.

```markdown
---
title: <drafted title>
labels: <label>, <label>
milestone: <milestone title>
---

<body>
```

Write the drafted body to a temp file (`$(mktemp -u /tmp/issue-body.XXXXXX).md`), then compose the draft from it into another (`$(mktemp -u /tmp/issue-draft.XXXXXX).md`). The literal `/tmp` is what a caller's `Edit(//tmp/**)` grant reaches (`${CLAUDE_PLUGIN_ROOT}/guides/temp-paths.md`).

```bash
# Create
bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-draft.sh" compose --title '<title>' \
  --label '<label>' --milestone '<milestone title>' --body <body-path> > <draft-path>

# Update: what you don't pass carries over from the issue as it stands
bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-draft.sh" compose --from-json <current-json> \
  --label '<label>' --milestone '<milestone title>' --body <body-path> > <draft-path>
```

Repeat `--label` per label, and drop `--label` or `--milestone` where Step 5 settled on none: the file says `none`. On an update, a `--label` replaces the issue's list rather than adding to it, so pass the labels it carries along with the ones Step 5 adds, and leave `--milestone` out unless Step 5 attaches one where it had none. Pass `--title` on an update only for a retitle the user asked for.

**The review is the gate, and nothing about writing the issue is asked before it.** A chat question offering to file the issue can open as a dialog that covers the draft presented above it, so a draft shown in chat and then put to a question is a draft the user may never have read. The review puts the draft itself on screen until they answer. `${CLAUDE_PLUGIN_ROOT}/guides/asking-for-approval.md` has why, and the rules for the chat question this step reaches only when the review didn't grade the draft.

Where the user asked only for the text, to paste into the web UI themselves, nothing publishes: print the title and body in a fenced block and stop, with no review.

### Open the review

The draft opens in `diff` mode, in [revdiff](https://revdiff.com), whether you're filing or updating: the user comments and you fold the comments in. Filing a new issue leaves `<current-path>` empty, so the draft shows against nothing, every line added; updating one diffs against the issue as it stands, so a label added or a retitle shows as a changed line beside the body's changes. A file the user edited with `e` comes back in `editedFields`, already written over the draft, and the labels, milestone, and title are theirs to edit there as much as the body. A new issue opens in `edit` where the user set `anchor.draft.mode` to `edit` (`REVIEW_MODE_SOURCE=config`), or where revdiff can't open and an editor can (`REVIEW_MODE_CONFIGURED=diff`): it opens in the user's editor, and whatever they save *is* the issue.

Run it as the review loop in `${CLAUDE_PLUGIN_ROOT}/guides/running-a-review.md` describes (probe, background launch, manifest, chat feedback while it's open, reading the verdict), opening the issue as it stands vs. the draft (when updating) or the draft alone:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-diff.sh" --skill issue --probe \
  --files <current-path> <draft-path> --name '<repo>#<number>' \
  --title '<repo>#<number>: <issue title>' --detail repo=<repo>
```

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/review-diff.sh" --skill issue --mode <REVIEW_MODE> --files \
  <current-path> <draft-path> --name '<repo>#<number>' \
  --title '<repo>#<number>: <issue title>' --detail repo=<repo>
```

`--name` names the reviewed file for the issue, in place of the draft's temp name, `<repo>` being the last segment of the *target* project's path: an update's file is `<repo>#<number>.issue.md`. A new issue has no number yet: pass `--name '<repo>'`, so the file is `<repo>.new-issue.md`, and title it `<repo>: <issue title>`. `--title` heads the review with the same reference and the issue's title.

**The manifest** opens with a line naming the write and linking where it lands, then the title, then the Step 5 metadata on one line, as markdown so the link is clickable. The first line takes the create form or the update form:

```markdown
New [`<project>` issue](<issue list url>)
Update [`<project>` #<number>](<issue url>)

Title: <drafted title>
Labels: <labels> · Milestone: <milestone title>
```

Where the link points:

- **Create:** the target project's issue list: `TARGET_URL` where a target resolved, else the web URL of the cwd repo's `origin`, plus `/issues` on GitHub or `/-/issues` on GitLab.
- **Update:** the issue's own URL, which the forge reports as `url` (GitHub) / `web_url` (GitLab).

Then the table: the tool from the probe, the sections the draft holds, and, where the author asked you to propose the acceptance criteria (Step 2), that they are your proposal. The metadata rides this one review rather than becoming a second gate. After the table, the next thing you say is the verdict.

What each verdict leads to here: `approved` files the issue from `<draft-path>` (**Write it**, below), which an approved review leaves holding the approved issue, the reviewer's edit included; `changes-requested` folds the comments in and re-opens the review on the revised draft; `rejected` files nothing and stops, with no fallback; `no-verdict` with `raw.exitCode` `undecided` asks Accept, Reject, or Reopen and acts on the answer (`${CLAUDE_PLUGIN_ROOT}/guides/running-a-review.md`); `sandboxed` runs the identical launch again outside the agent's sandbox, with no error banner; `incomplete`, any other `no-verdict`, a missing verdict line, and a probe reporting `REVIEW_AVAILABLE=0` file nothing and go to the next section.

### When the review didn't grade it

Walk the ladder in `${CLAUDE_PLUGIN_ROOT}/guides/review-fallback.md` with the draft file as the artifact; the document rungs apply. In the chat rung, the update path presents the diff against `<current-path>` (`git --no-pager diff --no-index <current-path> <draft-path>`, pasted into a fenced `diff` block) and the create path the whole file, front matter included, each under the manifest's link line.

Then ask the guide's question (`AskUserQuestion`, header `Unreviewed`), following `${CLAUDE_PLUGIN_ROOT}/guides/asking-for-approval.md`: the question alone in its message, after the draft is on screen, and the draft (the link line, title, metadata line, and body or diff) as the `preview` of the option that writes it. This skill's options:

- **Retry the review:** first, when the user can fix the cause.
- **Copy only:** print the title and body for the user to paste into the web UI themselves.
- **⚠️ Create the `<project>` issue without a review** (on an update, **⚠️ Update `<project>` #<number> without a review**): never first.
- **Stop:** first, when a retry can't reach a review. Nothing is written.

An answer typed in place of these is the change the user wants: revise and open the review again.

### Write it

Reached on an `approved` review, or on the ⚠️ choice above. On a 401/403 or similar auth failure, surface it and ask the user to refresh credentials. Don't silently fall back to copy-only (per the fail-fast-on-auth rule).

Read the approved file back first. Its front matter is what the reviewer approved, so it's what the write sets, whatever Step 5 proposed:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-draft.sh" split <draft-path> [--against <current-path>]
```

It prints `TITLE=`, one `LABEL=` per label, `MILESTONE=` (empty for none), and `BODY_FILE=`, the body alone, which is what the forge takes. On an update, `--against` adds what the review changed: `TITLE_CHANGED=`, an `ADD_LABEL=` or `REMOVE_LABEL=` per label, and `MILESTONE_CHANGED=`. A removal there is the reviewer's own edit, so it's asked for (ISSUES-10). On `ISSUE_DRAFT_ERROR=`, the reviewer's edit left the file out of shape: say what it names and reopen the review on the file as they left it. Nothing is written.

A label or milestone the reviewer typed has to be one the project defines (Step 5's listing; open milestones only). One that isn't goes to the user with `AskUserQuestion`, offering the close matches the listing has. Never create it.

`anchor` assigns new issues to you, and applies the labels and milestone in the same write. The canonical invocations — including the `glab api`-then-`glab issue update` two-step GitLab needs for a file-sourced body, and the update-from-file forms — live in the bundled forge cookbook (`${CLAUDE_PLUGIN_ROOT}/guides/forge-cookbook.md`), sections "Issue create", "Issue description update from a file", and "Labels and milestones".

When a target resolved (see **Target repo**), retarget these off the cwd repo: add `-R <TARGET_PROJECT>` to the `gh issue` calls; on GitLab substitute the URL-encoded `TARGET_PROJECT` for `:fullpath` and add `--hostname <TARGET_HOST>` on the `glab api` calls, and `-R <TARGET_URL>` on `glab issue update`.

Repeat `--label` per `LABEL=` (`ADD_LABEL=` on an update); drop a metadata flag entirely where the file holds none, and on an update, every flag for something the review didn't change. On `CAN_TRIAGE=0` (Step 5) drop every one of them, `--assignee` included, and skip the GitLab `glab issue update` follow-up: the write is the title and the body.

**Local images go up with the write.** When the body embeds a screenshot by local path, run this first, on the body about to be written:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/host-images.sh" <BODY_FILE> [--repo <path>]
```

On GitLab it uploads each image and rewrites its reference to the hosted url, so the calls below need nothing more. On GitHub it prints one `ATTACH=<path>` per image: add `--attach <path>` for each to the `gh issue create` / `gh issue edit` below, and `gh` uploads them and points the references at them. `IMAGES=0` means there's nothing to add. On `IMAGE_ERROR=`, surface it and stop; nothing was uploaded or written.

**On an update, back up the issue first.** Run `scripts/forge-backup.sh --kind issue --id <num> --expect-url <url>`, the url being the issue you linked when presenting the draft, as the cookbook's "Back up before an overwrite" describes, with the same retargeting. Write on `BACKUP_SAVED=1`; on a `BACKUP_ERROR=` line, surface it and stop.

```bash
# GitHub — create
gh issue create --title "<TITLE>" --body-file <BODY_FILE> --assignee @me \
  --label "<LABEL>" --milestone "<MILESTONE>"

# GitHub — update (edit has no --label; --add-label adds without replacing).
# --title on TITLE_CHANGED=1; on MILESTONE_CHANGED=1, --milestone, or
# --remove-milestone where MILESTONE is empty.
gh issue edit <num> --body-file <BODY_FILE> --title "<TITLE>" \
  --add-label "<ADD_LABEL>" --remove-label "<REMOVE_LABEL>" --milestone "<MILESTONE>"
```

```bash
# GitLab — create (API form so the body can come from a file), then the
# assignee and metadata in one porcelain follow-up
glab api -X POST projects/:fullpath/issues -F title="<TITLE>" -F "description=@<BODY_FILE>"
glab issue update <iid> --assignee <username> --label "<a,b>" --milestone "<MILESTONE>"

# GitLab — update (-F title only on TITLE_CHANGED=1; -m "" clears a milestone)
glab api -X PUT projects/:fullpath/issues/<iid> -F "description=@<BODY_FILE>" -F title="<TITLE>"
glab issue update <iid> --label "<added,…>" --unlabel "<removed,…>" --milestone "<MILESTONE>"
```

After the issue lands, print its URL, and announce it so a sibling that resolves
its own work from tracker URLs can see the new issue without scraping one out of
your prose:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/scripts/announce.sh" issue.created \
  "uri=<issue url>" "title=<TITLE>"
```

On a create only. Adding to an issue that already existed announces nothing: the
artifact a subscriber records already exists, and what this run changed is in your
report. The publisher exits 0 on every path, so this can never turn an issue that
landed into a tool call that failed.
