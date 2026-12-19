# 212 — Reflow a table once its formulas are ready

## Background

The table renderer at `0c1de78` measures text before inserting the grid.
The asynchronous previews in [211](211-incremental-mathjax.md) would have
changed those widths after insertion. The first layout may also split a
long formula across visual rows, so a visible run can contain only part
of the input.

## Decision

Submit formulas from the table's stored Markdown and keep the first grid
visible until the batch finishes. Publish one new layout if any formula
succeeded and the same table is still present.

## Why

The stored source already preserves cell boundaries and text properties.
Reusing it keeps the original markup intact through wrapping. The existing
pixel probe measures SVG display runs in the destination font context.
Counting a run once also lets ordinary words wrap on either side of it.

## Consequence

An unsupported formula keeps its text while the other cells can show
images. The same bounded text comparison used by deferred Markdown
preserves matching text and reinstalls the formatted properties.
Stream tests cover late replies, mixed results and corrections.

## Known limitations

One slow response delays that table's previews. A formula wider than the
available space keeps its intrinsic width, like an unbreakable word.
