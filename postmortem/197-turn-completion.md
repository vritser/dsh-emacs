# 197 — Settle prompts on the ordered turn stream

## Background

Commit `e3552ba` limited turn completion to prompts admitted by that turn.
At `39a19cd`, a second path still cleared every pending request and the
running indicator when the HTTP stop request succeeded. If the stream
closed turn A and started B first, the late reply for A erased B's state.
If A ended before that reply, the client could report a successful run
for the interrupted turn.

## Decision

The session coordinator settles a live turn from the execution event and
the renderer's admission evidence. The stop command acknowledges the
request locally and reports RPC errors. The host's end reason determines
whether to send a completion notice.

Immediate and deferred prompts share request construction, draft ownership
and rejection handling. Their visible feedback remains distinct because
only immediate prompts have an optimistic transcript block.

## Why

The dsh controller accepts a stop while retaining the inbox. The agent
records the actual outcome in the ordered session log. An HTTP reply
identifies neither the turn that ended nor the prompts that belonged to
it. Capturing all outstanding IDs at stop time would still include prompts
waiting for a later turn.

## Consequence

The [input tests](../test/dsh-test-input.el) cover both reply orders, a
rejected stop and overlapping prompts. A local dsh run with a blocking
test provider also delivered A's acknowledgement after B started and
verified that B retained its progress and pending request.
See the [0.9.0 fixes](../CHANGELOG.md).

## Known limitations

If the follow stream drops during cancellation, the client needs the
missing turn boundary from reconnect or replay to confirm the outcome.
The early-failure attribution limits in [196](196-prompt-turn-identity.md)
still apply.
