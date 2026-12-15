# 209 — Review and answer tool approvals inline

## Background

At `d6458f6`, permission requests used minibuffer readers through the shared
interaction slot. An approval could consume input meant for another
command, and answering while composing a draft required leaving the
composer. Approval requests also needed to remain actionable when a chat
was reopened or a different client received the decision, while durable
`approval/asked` / `approval/decided` records needed read-only review.

## Decision

- **Cards.** Each live approval delivery renders as its own transcript
  fragment keyed by event ID, with explicit **Allow once** and **Reject**
  buttons. A pending send disables the actions; errors restore them for
  manual retry. Acknowledgement collapses the card to its result while
  retaining the last displayed body for read-only review. The header uses
  the tool-row grammar (variant icon or state dot, tool name, title face and
  state-tinted chrome). Reason, command and the action footer are indented
  two columns; a bash command keeps the tool `$` prompt face, and a settled
  expanded body ends with a blank line.
- **Keyboard.** `C-c y` and `C-c n` act on the card at point, or on the
  oldest actionable request in the current chat. A sending or closed card
  never redirects the decision to another request. From an empty composer,
  `TAB` visits the action buttons; a nonempty draft still completes text.
- **Lifetime.** Closing a chat detaches its pending deliveries while
  retaining them and the core connection. They reattach after the matching
  follow snapshot has replayed tool calls. An implicit connection stays open
  until the last detached delivery settles; an explicit connection owns the
  stream until disconnect. Cancellation and connection loss retire actions.
- **History.** Durable audit records pair by audit ID across history pages
  and the snapshot-to-live boundary. Complete pairs render as read-only
  cards in the `approval-history` namespace. Partial pairs retain and merge
  their fields, and a live decision can complete a request from the opening
  snapshot. A local acknowledgement consumes a matching cached request if it
  arrives first. Audit events never authorize an action.
- **Diagnostics.** The result POST temporarily extends
  `signal-hook-function` to record only function names (never arguments) for
  a `wrong-type-argument` raised during transport cleanup, preserving any
  existing hook. The failure still restores the buttons for manual retry.

## Why

Putting the decision next to its reason and command preserves the draft and
makes the grant explicit; an ordinary keystroke cannot grant permission.
The host connection owns the right to answer, so a delivery can survive
chat closure and its HTTP callback can settle after the buffer disappears.
Approvals and questions are independent; neither should delay the other.

Audit IDs and waterfall event IDs come from different sources. Matching the
session, tool, call ID and original reason can suppress duplicate display
cards but must remain display-only: the original reason is kept because
`displayReason` is localized and can change with the selected language.

## Consequence

Requests appear inline and remain reviewable after approval, rejection,
withdrawal or expiry. The session list shows `[Approval]` for affected
chats, including detached deliveries. Reopening a chat or loading history
restores read-only decision cards, and an externally settled request can
appear immediately. Pending decisions survive reload on the same connection.
Button and shortcut actions share one submission path, including retry and
stale-callback protection.

## Known limitations

- Without a shared ID, repeated requests with identical matching fields are
  indistinguishable; if both call ID and reason are absent, the history row
  is kept because the tool name alone is ambiguous.
- The host persists the raw reason only. Reopened history can use a different
  language and may lack tool arguments.
- A new connection cannot resume an old waterfall; an incomplete audit pair
  alone produces no card. A failed HTTP submission leaves delivery uncertain
  and requires a manual retry; the turn may wait until interrupted.
