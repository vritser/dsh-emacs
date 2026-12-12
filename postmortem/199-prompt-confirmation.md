# 199 — Keep prompt confirmation through the HTTP callback

## Background

At `18de556`, the stream could confirm a user message before the HTTP
request failed. The renderer kept the correct row, but the coordinator
restored the draft and dropped the pending notification. A queue preview
could also disappear before the reply, taking the evidence of delivery
with it.

## Decision

Keep confirmation on the originating submission step introduced in
[184](184-pending-submissions.md). The coordinator accepts a matching
request ID from the inbox projection, an insertion in the ordered stream,
or the canonical message. The HTTP callback retains ownership of cleanup.

## Why

Each source answers a different question. A queue item proves receipt
before any turn claims it. A message identifies the transcript row to
keep. A turn ending before either record can help attribute a notification
but supplies no request ID. Inferring receipt from a missing preview or
marker would lose real rejections when a timer fires or a turn ends early.
Releasing the submission on receipt would let reload interrupt its callback.

## Consequence

The coordinator owns live progress and rollback. The renderer records
the inputs of each turn and retains the displayed row when a turn fails
before its message arrives. The last of HTTP completion and turn completion
can release any leftover row markers. See the [input tests](../test/dsh-test-input.el),
[queue tests](../test/dsh-test-queue.el) and [0.9.0 fixes](../CHANGELOG.md).

## Known limitations

If the HTTP failure arrives before any matching record, the client still
restores the draft. A later event cannot reliably distinguish restored
text from a new edit. A missing request ID cannot confirm a submission.
