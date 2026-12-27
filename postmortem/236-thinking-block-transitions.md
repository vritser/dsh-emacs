# 236 — Follow the draft once when a Thinking block closes

## Background

The [streaming changes](235-foreground-stream-replay.md) based on
`4ec9cc0` removed a second scroll during ordinary chunk delivery.
Closing a Think row still let the fragment UI recenter at the end of
the buffer. With a long draft and the cursor on the first line, that
scroll made a following window look like a history reader.

## Decision

Let the renderer take a single decoded chunk. Its sequence belongs to
the durable event, while a live chunk already has the attempt's key.
Choose the Thinking layout once per block. Both layouts share the
pending queue and full reasoning text.

Capture the following windows before closing a block. If reasoning
is queued, include it directly in the settled row. Leave fragment
position repairs enabled and let the new block follow each draft cursor.

## Why

The full text already includes every pending delta. Painting the last
batch just before replacing it adds a second edit and scroll. The
fragment UI knows the buffer end, but only the stream renderer knows
where each reader is editing. Keeping the sequence on the chunk also
lets both input paths share the same transition without a second event
argument to distinguish them.

## Consequence

[Stream tests](../test/dsh-test-stream.el) cover adjacent blocks, a
pending reasoning batch, the next text flush, a style change and both
layouts with the cursor near the start of a hundred-line draft.
[Lisp callers](../CHANGELOG.md) pass the decoded chunk alone.

## Known limitations

Expanded reasoning still lays out its body on visible updates. Reader
positions within a replaced fragment still follow the existing
[fragment policy](107-fragment-viewport-markers.md).
