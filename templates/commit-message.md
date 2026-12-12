# Commit message template

The shape of a commit message. The `commit` skill owns the *technique* — when to
squash vs. new-commit, the test gate, the visual-diff review. This file owns the
*shape*, so it's the place to edit as your preferences evolve.

## Format

Follow the seven rules from [cbea.ms/git-commit](https://cbea.ms/git-commit/):

1. **Separate subject from body with a blank line**
2. **Limit the subject line to 50 characters** — hard limit 72
3. **Capitalize the subject line**
4. **Do not end the subject line with a period**
5. **Use the imperative mood** — "Add feature" not "Added feature". Test: "If applied, this commit will _[subject line]_"
6. **Wrap the body at 72 characters**
7. **Use the body to explain what and why, not how**

Focus on the *why* — the code already shows the *how*. If the change is trivial
(typo fix, one-liner), a subject-only message is fine.

```text
Subject line here

Body paragraph explaining why this change was made, wrapped at 72
characters. Focus on context that isn't obvious from the diff.

Refs: https://app.clickup.com/t/8a1b2c3d
```

## Tense in the body

The subject has one tense, the imperative. The body describes two trees, the
one before the commit and the one after it, and its tense is how a reader
running `git log` or `git blame` a year later tells which tree a sentence is
about:

- **Before this commit**: past tense. *"The image built git 2.39.5."*
- **What this commit does**: present, or the imperative. *"This commit builds
  2.55.0"*, *"Build 2.55.0 instead."*
- **True on both sides**: present. *"The tool's postinstall exits 1 below git
  2.41.0."*

**The test, run on each sentence while drafting:** read it against the tree
after the commit. If it's false there, it describes the old state and needs the
past tense, or a *"Before this change, …"* marker. A present-tense sentence about
the old tree is a false claim about the code the message ships with.

- Bad: *"The image builds git 2.39.5 from source and installs the latest release
  of a CLI tool that needs a newer git, so the tool's `npm install -g` step began
  failing the image build."* The commit bumps `GIT_VERSION` to 2.55.0, so the
  first clause is false on the tree it describes.
- Better: *"The image built git 2.39.5 from source and installs the latest
  release of a CLI tool whose postinstall exits 1 below git 2.41.0, so the
  tool's `npm install -g` step began failing the image build. Build 2.55.0
  instead."* The old value is past, the new one present, and the tool's
  requirement, true on both sides, stays present.

A change that replaces a value always has this shape: the value it replaces in
the past tense, the value it sets in the present.

**A squash or an amend** describes the tree before the commit it rewrites and
the tree after the staged changes land on it. The tree in between, after the
prior commit and before the new changes, never reaches the branch, so the
combined message doesn't describe it.

**This is where the before-state belongs.** Live artifacts (docs, comments, a
README) describe only the current state and leave history to the commit
message; this rule is what lets the commit message hold that history without
misdescribing the tree. The same goes for the *drift artifacts* a CR
description avoids (`previously`, `used to`, `the old`): those frame a change by
what it replaces. Stating the defect the change fixes, in the tense that says
which tree has it, is not drift.

The rule governs every place `anchor` writes prose that spans a change: this
body, a squash's combined message, and a CR description, whose
[template](/templates/cr-description) carries it into a team's own sections.

## Trailers

A trailer is a `Key: value` footer line, set off from the body by a blank line.

- **`Refs:`** — a work-tracker link. When you mention a ticket while committing,
  `anchor` appends it: a full tracker URL is used as-is; a bare id is expanded
  against `anchor.workTrackerBaseUri` (e.g. `8a1b2c3d` →
  `https://app.clickup.com/t/8a1b2c3d`). Mention nothing and there's no trailer.
- **No attribution trailers.** `anchor` adds no `Co-Authored-By` and no
  `Generated with Claude Code` line — see the *Omit AI attribution trailers*
  ambient rule.

## Configuration

`anchor.commit.rules` adds a standing rule to every message — e.g.
`git config anchor.commit.rules "prefix the subject with the affected module"`.

`anchor.commit.verbosity` (1–100, unset behaves as `50`) decides how much prose
the **body** gets — a balance point, not a word budget. Below `100` the body
sheds asides first, then the decisions-and-alternatives prose, then the context
paragraph, down to a floor of one sentence of *why*. The subject rules above and
the `Refs:` trailer are off the dial: they hold at every setting.

See the [configuring guide](/guides/configuring) for the full key set (and the
CR-side `cr.rules` / `gitlab.rules` / `github.rules`).
