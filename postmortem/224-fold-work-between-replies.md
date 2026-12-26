# 224 — Keep assistant replies visible between work groups

## Background

The turn disclosure introduced in `9fe1b60` used a single final-answer
boundary. At `f4ae099` a recorded parent turn contained a long comparison,
a mid-turn child notification and a short addendum. The renderer hid the
comparison under **Completed in 42s**. In another turn it hid an update
sent alongside tool calls. Both texts were already in the buffer.

## Decision

Follow dsh Web's default of keeping all replies visible (`94ebbf124e`).
The renderer identifies work between rendered assistant bodies and excludes
reply actions. A single button controls those spans. Interleaved visible
input still prevents the outer fold. The protocol's final-answer predicate
and the renderer's answer candidate are redundant and have been removed.

The recorded subagent stop reason supplies the waking notice title, as in
Web `066f615cdf`. Missing or malformed reasons keep the generic title.

## Why

A later step does not tell us whether the main answer has already appeared.
The text properties already identify each body after streaming, Markdown
formatting and history replay. Hiding the gaps preserves transcript order
and lets each nested activity retain its own expansion choice. The first
overlay owns the other spans so search, reset and trimming share a lifetime.

## Consequence

The 10-second and 42-second turns each contain two separately located work
groups. Replaying the session in graphical Emacs verified that both groups
toggle together in each turn and no work overlay covers any of the seven
replies from the corrected request onward. Copy and Fork still target the
latest nonempty reply. See the [changelog](../CHANGELOG.md).

## Known limitations

Emacs has no final-only selector. Existing buffers need a fresh history
render to replace old disclosures. The checks measured buffer properties
and button behavior, without measuring redraw timing.
