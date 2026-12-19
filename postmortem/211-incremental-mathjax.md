# 211 — Publish math previews from the chat buffer

The table limitation is superseded by [212](212-table-math.md).

## Background

At `0c1de78`, small deltas are formatted in place. Large replies use
[idle preparation](036-bounded-stream-markdown.md) and settled history
can be inserted from a string. In a prototype the MathJax callback for
a large reply arrived after the preparation buffer had been killed.
An incomplete display containing `f[a](x)` also lost its link-shaped text
before the closing delimiter arrived.

## Decision

Mark formulas in the Markdown pass and submit them only after publication
in the chat. Use the optional GNU ELPA MathJax library for local asynchronous
SVG conversion. Keep previews off by default.

## Why

The parser owns code boundaries and can protect partial formulas before
links and emphasis consume their source. The live buffer owns the eventual
target. An occurrence-specific marker plus a source check lets later text
arrive without invalidating unrelated requests. A whole-buffer change tick
would discard useful work whenever the assistant continued speaking.

## Consequence

No TeX process or image cache is managed by dsh. Rendered formulas retain
their copyable source. Stream tests cover deferred publication, adjacent
formulas, a correction, buffer death and appending on the closing line.

## Known limitations

MathJax 0.1 uses the Emacs 29 macro `with-memoization`. Older Emacs builds
retain text. Dollar delimiters are ambiguous around prices. Formatted tables
keep literal formulas because replacing a cell after measuring the columns
would move the borders. Reflowing already published tables is deferred.
