# 225 — Show context-injection rows

_Superseded by [245](245-context-recall-only.md) for ordinary injections._

## Background

A `user/message` record can carry host context as well as authored text.
At `bfe890d` dsh-emacs decoded its source kind, name, provider and stop
reason but hid every non-human source except goals, retries and claimed
wake notices; a `skill-invocation` only decorated the preceding gesture.
Consequently workspace instructions, runtime-context snapshots,
skill-catalog replacements and time context were absent from the
transcript.  dsh Web shows them as collapsed **Context injection ·
<producer>** rows, naming an instruction file (`AGENTS.md`), a catalog or
a source kind.  Postmortem 159 had rejected this as a possible wall of
system-reminder prose; the Web rows and a direct request superseded that
tradeoff.  The renderer also lacked the instruction paths and recall labels
that the Web producer label uses.

## Decision

After the human, goal/retry, claimed-wake and skill-invocation branches,
render every remaining `user/message` as the existing minimal collapsed UI
fragment: **Context injection · <producer>**, or **Context recall ·
<labels>** for a `session-reference`.  `dsh-protocol-message--from-alist`
derives a `source-label` field from the durable source: unique
instruction-change paths in first-seen order, recall labels, the skill
name, or the source-kind fallback.  The body is the decoded model-facing
text.  No new event or request encoder is needed.  This mirrors dsh Web's
`ContextInjectionRow` and `contextProducer`.  Rows leave the minimal
fragment's blank-line padding off, so consecutive injections stack tightly
as they do in dsh Web.

## Why

Context is part of what the model saw; omitting it made the transcript
incomplete and left the reader unable to find which instruction file or
catalog was injected.  A collapsed row gives that record without a
transcript wall, reuses the existing fragment state machine (fold state,
replay identity, search and scrolling), and leaves skill-invocation
decoration and wake attribution intact.  The producer comes from the
durable source, never from body text, so an unknown source kind remains
visible honestly by its kind.

Rejected alternatives: showing the bodies inline (the wall postmortem 159
avoided); introducing a context-summary event even though the full record
is already present; and keeping the old silent skip, which loses injected
context provenance.

## Consequence

`dsh-protocol-message` gains `dsh-protocol-message-source-label`; the
renderer owns `dsh-emacs-render--context-injection-block`, its
`context-injection` fragment status, and the Web-matching icon (the `⤓`
fallback without SVG, a muted dot in `simple`).  A context row sits inside
the turn's existing work-details disclosure like other process activity;
`RET` expands its text.  `session-reference` rows get the `Context recall`
title.  The UI styling, architecture and customization guides plus the
changelog describe the behavior.  Tests cover the four visible source
kinds, path-label ordering, a custom kind, context recall, folded bodies,
history replay and the work-details boundary.  This supersedes the
context-row alternative in postmortem 159 without changing its trigger
attribution decisions.

## Known limitations

The body is the raw model-facing text inside the common fragment; dsh Web's
form-specific summaries and layouts (instructions, catalog, recall) are not
rebuilt.  Context rows do not add to the tool-category activity summary and
break adjacent activity groups.  This records uncommitted work based on
`bfe890d`.
