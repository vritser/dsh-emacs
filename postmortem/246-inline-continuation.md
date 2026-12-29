# 246 — Keep Continue beside the failure title

## Background

The [manual continuation](202-manual-continuation.md) button introduced in
`5a88540` sat below the error message. With a long provider response the
link could appear closer to the input prompt than to the failed turn.

## Decision

Show **↻ Continue** in the chat accent color beside **This turn failed**.
Keep the button on its own indented line below the details when the
header lacks room.

## Why

The title folds the details and the button starts a new request. Keeping
the button separate from the title text preserves both actions. The
fragment renderer already measures the labels on each redraw, including
the error code and configured separator. It can place the whole button
without shortening either label to make room.

## Consequence

Folding the error leaves the action available. Approval buttons keep
their own line. See the [changelog](../CHANGELOG.md).

## Known limitations

Changing window width alone does not redraw existing fragments. The
next redraw, including a fold or expansion, uses the new width.
