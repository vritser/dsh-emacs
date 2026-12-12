# 198 — Give the renderer ownership of transcript replay

## Background

At `39a19cd`, live delivery and snapshot replay each checked for a local
echo before dispatch. A snapshot message with session links took a third
route. All three advanced the same sequence anchor. The history loader
identified older pages by intent, while batch rendering also required
an insertion marker. A turn can start before any row exists.

## Decision

Route accepted records through the same event dispatcher. The renderer
owns the echoed row from insertion to confirmation or rejection. The
sender identifies it by the request ID introduced for matching in
`5fd0f6b`. The renderer keeps opening and admission evidence in one
turn-local plist. Inbox projections and the ordered transcript retain
their separate lifetimes.

A batch with an exclusive sequence bound is an older page. Its temporary
marker, stream and turn state belong to the renderer. The history loader
owns pagination and the reader's window positions.

## Why

Requiring a marker to isolate a page allowed an old turn ending to erase
the current turn's admission evidence. Adding a guard to one callback
would still leave other page state exposed. Deciding once at the batch
boundary also removes the need for each caller to coordinate marker
cleanup, following and stream flags.

## Consequence

The [history tests](../test/dsh-test-history.el) reproduce an older page
arriving before the first visible row followed by a live failure. The
[event tests](../test/dsh-test-events.el) check that both live delivery
and snapshot replay confirm a normalized mention exactly once.
Direct callers of the batch function must use the
[new arguments](../CHANGELOG.md). See the [rendering flow](../docs/architecture.md#event-rendering-flow).

## Known limitations

The renderer still needs the host's prompt ID for exact confirmation.
A missing opening claim remains subject to the attribution limits in
[196](196-prompt-turn-identity.md).
