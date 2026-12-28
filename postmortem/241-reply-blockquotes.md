# 241 — Quote assistant replies as Markdown

## Background

The [context commands](239-editor-context.md) in `d21def8` put a label
and a code fence around every excerpt. For a reply quoted in its own
chat, the label repeated the selection type without identifying a source.

## Decision

Use a Markdown blockquote for a reply, its paragraph or a selection
wholly within that reply. Keep the existing labels and fences for
editor excerpts and [diffs](240-native-turn-diff.md) (`5a3410b`).

## Why

Source locations help readers find code again. A quoted reply needs a
clear boundary with the next question. Markdown can treat a following
line as part of the quote, so the draft includes a blank line after it.
Inside the quote, a bare `>` preserves a paragraph break.

## Consequence

The input module checks the selected range against the message boundary.
Selection direction and a final newline do not change the format.

## Known limitations

Selections spanning messages keep the transcript location and fence.
The quote captures the rendered reply as it appears at invocation time.
