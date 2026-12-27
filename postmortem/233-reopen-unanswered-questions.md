# 233 — Keep unfinished questions across chat closure

## Background

At `ab2f63c`, closing a chat during a question left the reopened transcript
showing **Ask question · waiting** with no way to select an answer.
The interaction queue introduced before `ada34d6` dropped a batch as soon
as its reader opened. Queued batches still pointed to the old buffer.
The chat's `session/follow` snapshot restored the tool call, but only the
core `$events` delivery carried the right to answer it.

## Decision

Keep the active batch in the question queue until input finishes. Closing
the chat detaches its deliveries, releases the chat's watches and interrupts
its reader after the close hook returns. On the same connection, the next
matching follow snapshot restores the deliveries and their deadline watches.
Read the entire batch again. Remove it before submitting a decision.

## Why

The host accepts one result for the entire batch. Starting over lets the
user review every choice before submission. A detached batch can wait
without blocking another chat or keeping a timed wait claim open. The
existing queue also handles withdrawal and connection retirement.

Emacs restores the original buffer when exiting completion. A GUI probe
that killed that buffer in the middle of a read reported
`Selecting deleted buffer`. A temporary buffer keeps the reader alive
through its own cleanup. Deferring the abort lets the kill finish, and
checking the prompt owner protects any subsequent reader.

## Consequence

An unanswered delivery retains an implicit connection, as an approval
already did in `e7443c9`. A remote cancellation can release the last
owner. Explicit `C-g` still abandons the group. See
[question prompts](../docs/customization.md#ask-question-prompts) and
the [changelog](../CHANGELOG.md).

## Known limitations

Partial input is discarded. Host deadlines still apply while the chat is
closed. A disconnected client needs a fresh delivery for a foreground
question. History alone cannot authorize a reply.
