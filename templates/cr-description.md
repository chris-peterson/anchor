# CR description template

The shape of a change-request description: which sections, in what order, and
what each is for. The `prepare-review` skill owns the *technique* for realizing
this shape — deep-link construction, before/after mermaid, screenshots, the
output checklist. This file owns the *shape*, so it's the place to edit as your
preferences evolve.

Draft each section in order, filling from the changeset and the author's
answers in Step 2. Sections marked *(rare)* or *(conditional)* earn their place
only when they carry something a reviewer needs — omit them rather than pad.

**Use the heading names verbatim.** The section names below — **Context**,
**Review guide**, **Approach & trade-offs**, **Testing**, **Validation** — are
the canonical headings that appear in the description as written, not
paraphrasable suggestions. Don't rename them into invented alternatives ("What
it does", "What to review", "Where it's been used") — reviewers (and your own
future passes) scan for the canonical names. The numeric prefixes (`1.`, `2.`)
in this file are template organization only; emit the bare name (`## Context`,
`## Review guide`). Omit a section that doesn't apply; never rename one.

**How much to write is configurable, on two axes.** `anchor.reviewBudgetMins` is
the minutes of focused review you expect this CR to get — it decides *what to
include*, so a tight budget (≈5) leads with the essentials and cuts asides.
`anchor.cr.verbosity` (1–100, unset behaves as `25`) decides *how much prose* the
included material gets — a balance point, not a word budget. A standing rule can
be added to every description via `anchor.cr.rules`; `mr`/`pr`-prefixed keys
override both `cr.rules` and `cr.verbosity` per forge. See the [configuring
guide](/guides/configuring) for the full key set.

**This file decides which sections a description has; `cr.verbosity` only decides
how long each one runs.** The *(rare)* and *(conditional)* markers below are the
gate, and they are the only gate — a section that meets its condition appears at
every setting, including `1`, and one that doesn't appears at none. Verbosity
abbreviates a section; it never removes one. (Removing a section removes
information, which is what `reviewBudgetMins` is for.) Each section carries an
**At lower verbosity** note saying what it sheds and what it keeps, and
[the verbosity guide](/guides/cr-verbosity) renders one real changeset at five
settings so the levels are calibrated against output rather than adjectives. Two
things are never cut at any setting: **one sentence of *why***, and the **Review
guide's deep links**.

## 1. Context *(first heading — target a 30–60 second read)*

- What system/feature does this touch, and what does it do today?
- What problem or need drove this change? Use the author's *why* from Step 2.
- Link any ticket, incident, or design doc. Mention a tracker URL or a bare id
  and `anchor` links it — expanding a bare id against `anchor.workTrackerBaseUri`.
- Reference each forge issue the CR resolves as `Closes #<n>` (on GitLab,
  `Closes <group>/<project>#<n>` for one in another project). `Closes` is a
  closing keyword on both forges, so the merge to the default branch closes the
  issue. Any other mention, such as `Refs #<n>`, links the CR and the issue: each forge
  shows the CR on the issue, and the issue stays open.

**Two short paragraphs, and the reviewer should know what this CR does by the end
of the first.** Orientation earns its words only as much as the reviewer needs to
follow the problem; a third paragraph of runway before the change appears means
the orientation became the subject. If the diff plus a one-line *why* gets the
reviewer there, write that and stop.

Three patterns that pad Context without informing it:

- **Flavor about the status quo** — *"Short, lowercase, quick to type."* True,
  and it changes nothing the reviewer decides. Describe today's behavior only
  where the change acts on it.
- **Rejected alternatives** — *"and none of the planning semantics: no rollup, no
  dates, no percent-complete."* That's *Approach & trade-offs* material, and only
  when a reviewer would otherwise question the choice. In Context it defends
  against an objection nobody raised yet.
- **Analogy before substance** — reaching for a comparison ("forge products solve
  this with a milestone") before stating what the change does. Lead with the
  change; keep the analogy only if it's shorter than the plain statement.

Padding Context to feel substantive is a failure mode, not thoroughness.

**Mark which tree each sentence describes.** A description spans the target
branch as it is and as it will be once the CR merges, and its tense says which,
by the rule a commit body follows
([Tense in the body](/templates/commit-message?id=tense-in-the-body)): past
tense, or a *"Before this change, …"* marker, for the tree the CR changes;
present for what the CR does and for what holds on both sides. Read each
sentence against the tree after the merge; one that's false there describes the
before-state and has to say so. That holds in every section below, and the
composition rules under
[Honoring a project's forge template](#honoring-a-projects-forge-template) carry
it into a team's own headings.

**A visual change puts its screenshots at the end of Context**, before the Review
guide. When the change is to rendered output, the before/after is how the reviewer
learns what changed, so it goes where they read first rather than after the
sections they may stop before reaching. The capture and upload steps are in the
[CR formatting guide](/guides/cr-formatting).

**At lower verbosity.** The second paragraph folds into the first, then the first
narrows to the problem and what the change does about it. Floor: the *why*
sentence. Cutting past that leaves a description saying only *what*, which is the
thing the diff already says.

## 2. Review guide

Route reviewer attention by criticality, highest-value-per-minute first. Assume
reviewers skim from the top and stop when they run out of time; put the most
important files at the top. Pick tiers that fit the changeset; skip tiers with
no meaningful material. Don't put time budgets in headers — let ordering speak.

A bullet's destination names the path and a distinctive token from the line it
points at; `anchor` resolves that to the line and writes the forge URL in. The
angle-bracket form carries a token with spaces or parentheses, and a bullet with
no token links the file.

```markdown
**Critical path**
- [`path/to/most-critical-file.ext`](anchor:path/to/most-critical-file.ext#resolveToken) — the core change; everything else supports this

**Integration points**
- [`path/to/caller.ext`](<anchor:path/to/caller.ext### Wiring the resolver in>) — how the core change is wired in
- [`path/to/config.ext`](anchor:path/to/config.ext#--new-flag) — new flag/setting

**Ancillary**
- [`path/to/tests.ext`](anchor:path/to/tests.ext) — coverage for the new behavior
- [`path/to/docs.md`](anchor:path/to/docs.md) — updated docs

**Mechanical** — renames, formatting, generated files. Skim only.
```

**Each bullet is a pointer, not a paragraph.** A bullet is a deep link plus *at
most* a one-line trailing clause — and that clause earns its place only by
routing the reviewer: *what to look for*, or *why this change matters*. If the
only thing it would say is *what changed*, drop the clause and leave the bare
link. The reviewer is one click from the change; restating it is the "described
the *what*" failure. Never expand a bullet into numbered prose steps that walk
the edits ("remove the X block", "drop the Y key") — the deep-linked change
already shows them.

**Unrelated concerns get a group each.** Where the changeset carries changes
that neither needs (a fix and an unrelated refactor, a feature and a dependency
bump), the guide opens with one line naming them as unrelated, then gives each
its own group, headed by the concern, with tiers inside a group where it has
them. A reviewer can then judge, approve, or ask about one without reading the
other. The line states what the CR holds; whether to split it is the author's
call, and the guide doesn't argue for one.

```markdown
This CR carries two unrelated changes: the retry fix and the logger rename.

**Retry fix**
- [`src/upload.ext`](anchor:src/upload.ext#retryOn503) — the core change

**Logger rename** — mechanical. Skim only.
```

The Review guide routes attention; it is not where author-homework lands. A
"confirm the plan shows only the destroy of X, Y, Z" line is a check *you* run
before requesting review — it belongs in a personal checklist, not the guide
(see the `prepare-review` skill, Step 3 "What to avoid").

Use whatever tier labels fit the changeset (e.g. *Core logic / Glue / Tests /
Mechanical*, or *Security-sensitive / Refactor / Cleanup*). Headers describe the
**kind** of change, not the time it takes. "Critical" means: where a bug would
hurt most, where a reviewer's judgment adds the most value, or where the core
design decision lives. Always deep-link to the actual line — see
[cr-formatting](/guides/cr-formatting) for the placeholder form and what to do
when a token resolves to more than one line.

**A changeset with one place to look gets one bullet, with no tiers.** Link it and
say what to look for there, or leave the link bare. Don't say that it's the only
place: *"the only change"* and *"is the whole change"* tell the reviewer how
little there is to read, which the diff shows and which primes them to look less
closely ([loaded framing](/guides/loaded-framing)).

- Bad: *"[`.gitlab-ci.yml`] the only change; the image isn't published yet"*
- Better: *"[`.gitlab-ci.yml`] the image isn't published yet, so this pipeline
  fails until it is"*

**At lower verbosity the links stay and the words around them shrink.** This is
the section a low setting protects, because it's the highest value per minute a
reviewer has. The clauses shorten to one line each; then the tier headings
collapse into a single list and only the entries that genuinely route attention
keep a clause. A bare deep link is a complete bullet — what a low setting must
never do is drop links to stay short.

## 3. Approach & trade-offs *(rare — only when a reviewer would otherwise question the choice)*

Key decisions and the alternatives you rejected: "I chose X over Y because Z."
If you're defending against an objection no one raised, cut the section.

**At lower verbosity.** The alternatives go first, then the reasoning, leaving
the decision and one clause of why. Floor: a single sentence naming the choice.
If the choice was contested enough to earn the section, a reviewer needs to know
it was made — so the section stays even at `1`.

## 4. Testing *(rare — only when CI doesn't cover it and the reviewer needs to know)*

Mention testing only when it's *unusually* relevant to the reviewer's
assessment: hard-to-test code paths, environments tested against beyond CI, or
coverage decisions the reviewer might push back on. If the suite runs in CI,
reviewers already assume it ran — don't repeat.

**At lower verbosity.** Narrows to the gap itself — what CI doesn't cover —
dropping the explanation of why it doesn't. Floor: one sentence. The bar for
appearing at all is the *unusually relevant* test above, and the dial doesn't
move that bar.

## 5. Validation *(conditional — when correctness is best shown by real-world use)*

Some changes can't be fully judged from the diff and the rendered artifact alone
— their correctness only surfaces when the change *composes* with something real.
The unifying test: *would a reviewer trust this more knowing it had already
worked in the real world?* If yes, this section records that evidence. Two common
cases:

- **Shared component** consumed by other repos by semver or git ref (terraform
  module, library, base config). Subtle issues (plan-diff churn, `set`-vs-`list`
  ordering, missed `for_each` rekeys, library semver compat) only surface when
  the change *composes* with a real downstream consumer.
- **A tool, skill, or automation whose value is the work it drives.** The diff
  shows what the tool *says*; the evidence a reviewer wants is what it *did* —
  the real runs (deploys, pipelines, tickets) it has already produced.

**Ask the author what validation looks like — don't guess it.** When either
signal above fires, ask rather than inventing a checklist; the author's answer
fills this section. Record it as one or more evidence rows:

```markdown
- [ ] **Validated against a consumer** — `<consumer or sandbox>` — observed: `<what the author saw>`
- [x] **Exercised in production** — `<the real run / deploy / ticket>` — observed: `<what it produced>`
```

Skip this section when the diff plus CI already settle correctness — an ordinary
self-contained service or UI change ships its own production validation and needs
no separate evidence row.

**At lower verbosity.** The framing prose around the rows goes; the evidence rows
themselves never do. Floor: the rows alone under the heading. This section
carries *evidence* a reviewer cannot derive from the diff, so there is no setting
at which shortening it means deleting it.

## Honoring a project's forge template

The sections above are `anchor`'s default shape. When a project ships its own CR
template, that template is the team's required scaffolding — `anchor` composes
its prose **into** that shape rather than replacing it.

`prepare-review` resolves one before drafting, most specific level first — the
first level that answers wins, so a template the repo ships always beats an
inherited one:

- **GitLab:** the project's own default-description-template setting, then
  `.gitlab/merge_request_templates/*.md`, then whatever the project *inherits*
  from a parent group or the instance
- **GitHub:** `pull_request_template.md` under `.github/`, the repo root, or
  `docs/` (or a `PULL_REQUEST_TEMPLATE/` directory in any of the three), then the
  same locations in the owner's `.github` repo
- **Either forge:** the repo named by `anchor.cr.templateRepo`, as a backstop when
  nothing above answers

Where a level holds more than one template, `default.md` (case-insensitive) wins;
failing that, the author is asked which to use, because shipping several is a
deliberate choice.

When a template is found:

- **Fill the sections it defines** with `anchor`'s prose, mapping `anchor`'s
  Context and Review guide into whatever headings the template provides.
- **Context's framing goes wherever its content does.** Context names the change
  in its first paragraph, so each sentence in it reads relative to the change. A
  template that asks for the problem in one section and the fix, a done-when
  checklist, or test coverage in others gives a sentence nothing to read against,
  so the tense has to carry it (*Mark which tree each sentence describes*,
  under Context above):
  - The section that receives the *why* names the change and marks the
    before-state: *"Before this change, …"*, or the past tense.
  - Sections that describe the result (a changes list, done-when items, test
    coverage) describe the tree after the change, the way a commit subject
    completes *"If applied, this commit will…"*.

  No present-tense sentence about the before-state goes unmarked, whichever
  heading it lands under.
  - Bad: **Problem** *"The image builds git 2.39.5, and the CLI's postinstall
    exits 1 below 2.41.0."* **Changes** *"The image builds git 2.55.0."* Both
    read as the target branch after the merge, and they contradict each other.
  - Better: **Problem** *"Before this change, the image built git 2.39.5, and
    the CLI's postinstall exits 1 below 2.41.0."* **Changes** *"The image builds
    git 2.55.0."*
- **Preserve the *reviewer-facing* structure verbatim — strip the *author-facing*
  scaffolding.** The test for every template line: is it there for the reviewer,
  or to guide *you* while authoring?
  - **Keep** — section headings, and checklists the approver acts on (a team
    review-prep checklist is the team's wording, not `anchor`'s to reword or
    drop). A checklist of claims about the change is the exception: an item
    nothing can verify is dropped (see the checkbox rule below).
  - **Strip** — a section's placeholder / helper text (`< Type your summary here >`,
    `(Paste any relevant logs…)`, `###### Summarize the reason…`), and the
    required / optional status annotations on its heading (`## Summary - (*Required*)`,
    `- (*Optional*)`) — those tell the author which sections to fill, not the reviewer
    anything. That text is a prompt *to the author*, not content, and must never
    survive into the shipped description. The same goes for static "reminder"
    sections whose links or prose
    are dev-time scaffolding (how-to / wiki links, "track your MR in Slack") rather
    than anything about *this* change — drop them. `scripts/template-check.sh`
    is the backstop: it lists any of the template's own placeholders (a `TODO` /
    `TBD` / `FIXME` / `XXX` line, an HTML comment, a `<…>` prompt) still in the
    draft.
- **A section you have no data for** — optional → drop it; required → prompt the
  user for content (offer an opt-out / explicit "N/A"). Never ship a bare heading
  trailed by its own filler instructions.
- **Every checkbox is a claim, and its state is verified, not inherited.** Sort
  each item first:
  - **Approver actions** ("Reviewer: confirmed the migration ran") are the
    reviewer's to tick. Keep them verbatim and unchecked.
  - **Claims about this change** ("Tests added", "Includes a breaking change",
    "Docs updated") are the drafter's to settle. Check each against evidence you
    can reach: the diff, a test run from this session, the pipeline, the linked
    issue. Tick it when the evidence shows it true, leave it unticked when the
    evidence shows it false, and **drop the item** when nothing you can reach
    settles it either way.

  A box's state in the template or in the CR's existing description is the claim
  under test, never evidence for it. Re-derive every box on every run, updates
  included: a box ticked when the CR opened can be false after the next push.
  Name the items you dropped when the draft goes to review, so the author can
  restore one they can vouch for.
- **A checklist item that demands justification is answered with fact, not
  meta-commentary.** When a template says "explain why none of these apply" or
  "justify your selection," satisfy it with the factual reason Context already
  carries — not narration about which box is ticked ("which is why *None of the
  above* is checked below") or defensive softeners ("not a new capability",
  "purely additive"). State the fact that makes the box correct; don't describe the
  box.
- **On a structure conflict, the team template wins.** `anchor` doesn't reorder
  or rename the template's sections; it supplies the writing inside them. The prose
  discipline (criticality ordering, why-not-what, terseness) still governs that
  writing.

This is the team-shared half of `anchor`'s customization model: per-project knobs
live in `git config anchor.*`, and CR structure lives in the forge's own
template. See the [configuring guide](/guides/configuring).
