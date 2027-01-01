# Loaded framing

Reader-facing prose — commit messages, CR descriptions, issue bodies, and any
doc or reply a human reads — should carry the facts and nothing else. Loaded
framing (blame, hyperbole, self-judgement, defensive softeners) adds noise that
prompts the reader to evaluate the *tone* instead of the *change*. The factual
claim usually survives the trim just fine, and reads cleaner for it. `anchor`'s
prose skills consult this guide for the tone discipline — `commit`,
`prepare-review`, and `issue` all defer here.

## Patterns to cut

- **Temporal/historical blame.** Phrases that frame prior state as a fault:
  *"have always omitted X"*, *"has never worked"*, *"the old code was wrong"*.
  Drop the temporal frame; state what *is*.
  - Bad: *"The serializer has always omitted file and line attributes."*
  - Better: *"The serializer omits file and line attributes."*

  Dropping the blame doesn't drop the tense. In a commit body or CR
  description for the change that fixes it, the sentence above is false on the
  tree it ships with; there it reads *"Before this change, the serializer
  omitted file and line attributes"*, which states the defect without the
  blame. The present-tense version is right where the prose describes the code
  as it stands, as an issue body does. The rule is *Tense in the body* in the
  [commit-message template](/templates/commit-message?id=tense-in-the-body).

- **Minimizing qualifiers about size or scope.** Anything that leads with the
  change's small footprint, whether an adjective (*"one short block"*, *"a tiny
  fix"*, *"trivial change"*), a count used as a framing device (*"one line, in
  …"*, *"just a one-liner"*, *"only N lines"*), or a totalizing claim that the
  change amounts to just one thing or one kind of thing (*"the only change"*,
  *"the whole change is prose"*, *"that's the entire change"*, *"it's all just
  config"*). Even on a genuinely
  small diff, lead with *where* the change is, not *how little* it is — the
  reader can see the diff, and being told it's small primes them to
  under-scrutinize. The totalizing form does that and asserts completeness on
  top of it: it tells the reader there is nothing else to go looking for, which
  is the reviewer's finding to make.
  - Bad: *"The fix is one short block in `CreateTestCaseElement`."*
  - Better: *"This change adds a block in `CreateTestCaseElement`."*
  - Bad: *"No script plumbing needed, so the whole change is prose."*
  - Better: *"`prepare-review.sh` already collects every `anchor.*` key, so the
    changeset is prose across the template, the skill, and the guides."*
  - Bad: *"`.gitlab-ci.yml`: the only change; check the image tag."*
  - Better: *"`.gitlab-ci.yml`: check the image tag."*

  `scripts/prose-check.sh` lists the common phrasings in a drafted CR
  description before it goes to review.

- **Self-congratulatory adverbs.** Adverbs that judge your own code's
  correctness: *"correctly omits"*, *"properly handles"*, *"rightly returns"*.
  If the code is right, you don't need to say so; if it isn't, the adverb won't
  save it.
  - Bad: *"The logger correctly omits the attributes when source is empty."*
  - Better: *"The logger omits the attributes when source is empty."*

- **Defensive softeners on technical claims.** Adverbs that pre-empt pushback by
  emphasizing safety: *"purely additive"*, *"completely backward-compatible"*,
  *"totally safe"*. The qualifier signals you're defending against an objection,
  which invites the reader to go look for it.
  - Bad: *"The change is purely additive."*
  - Better: *"The change is additive."*

- **Appeals to precedent / normalizing claims.** Framing the change as routine
  to pre-empt scrutiny: *"injected the same way ~30 other classes already do"*,
  *"follows the existing pattern"*, *"the standard approach"*. Whether something
  is common is the reviewer's call, and the count is unverifiable noise — stating
  it primes them to under-scrutinize. Say what the code does; if a convention is
  genuinely load-bearing (the reviewer must follow it), cite the one concrete
  example rather than asserting ubiquity.
  - Bad: *"EventContext is injected the same way ~30 other classes already take it."*
  - Better: *"EventContext is injected via the constructor."* (or drop it — the diff shows the injection)

## Exceptions

- Load-bearing claims where the qualifier is the point — *"passwords are never
  logged"* is a security guarantee, not hyperbole.
- Explicit deprecation notices, where naming the prior state is the announcement.
