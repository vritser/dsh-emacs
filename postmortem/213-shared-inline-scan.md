# 213 — Recognize formulas during inline Markdown scanning

## Background

The MathJax work in [211](211-incremental-mathjax.md), based on
`0c1de78`, protected formulas before Markdown could rewrite their source.
Its preliminary scan repeated the fence, code and destination checks from
[150](150-markdown-resource-boundaries.md). It could also interpret a
backtick in a URL as the start of code and skip a later formula.

## Decision

Scan the ready region from left to right before editing. The first opener
determines how to consume the span. Code, formulas and link destinations
are opaque. Link labels can contain code, formulas and images. The same
fence markers bound the inline scan and locate a pending fence when the
watermark advances.

## Why

Recognizing a formula consumes link-shaped TeX such as `$f[a](x)$`.
Recognizing a link first keeps dollar signs in the target literal. The
scanner already knows the matching backtick width before removing a link
can bring two unrelated runs together. Deleting just heading prefixes
and emphasis delimiters preserves those positions. Resolved links still
release their markers before emphasis as in
[171](171-markdown-marker-lifetime.md).

## Consequence

A regression test combines a heading, a link, inline code, fenced code
and formulas. Each pass locates fences once and parses the one link once.
The real server returned the same 589 text chunks and all 14 previews
were present before the final message. Each table reflowed once.

## Known limitations

The watermark can revisit an unfinished line on the next flush. MathJax
startup and pixel measurement during table layout remain separate costs.
