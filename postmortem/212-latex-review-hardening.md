# 212 — LaTeX preview hardening after review

## Background

The LaTeX preview in
[210](210-latex-math-rendering.md)/[211](211-latex-scale-and-tables.md)
shipped with previews on by default, a quadratic dollar scanner, and math
detection that ran late enough to let link parsing and emphasis pass through
formula content. Review of the PR surfaced three blockers — security,
performance, and Markdown compatibility — plus a refresh bug for standalone
`pmatrix`-style environments.

## Decision

- **Security:** `dsh-emacs-markdown-latex` is now `nil` (opt-in). `latex`
  runs with `-no-shell-escape`, in a private temp directory, and each
  `latex`+`dvipng` run is bounded by `dsh-emacs-markdown-latex-timeout`
  (default 10s) via `make-process` + `accept-process-output`.
- **Performance:** the inline `$...$` scan stays on one line and, when no
  closer exists, continues from where the scan stopped instead of rescanning
  each dollar, making it linear.
- **Compatibility:** math ranges are detected before link/image parsing so
  `$f[a](x)$` keeps its `[a](x)`; the emphasis passes skip a delimiter pair
  whose opening or closing delimiter sits inside a math/code range, so
  `**value $x$ today**` stays bold while a stray `*` inside `$...$` no longer
  pairs across the formula.
- **Refresh:** the wrapped LaTeX source is stashed on each rendered fragment,
  so `dsh-emacs-markdown-latex-refresh` re-renders `pmatrix` etc. correctly.

## Why

Off-by-default is the only safe default for content passed to an external
tool; `-no-shell-escape` blocks `\write18` and a timeout prevents a hanging
tool from freezing Emacs. The linear scan and delimiter-boundary check keep
math from distorting ordinary Markdown without a hard gap boundary, which had
broken bold spans crossing a formula.

## Consequence

Users must enable `dsh-emacs-markdown-latex` explicitly. Math no longer
swallows link targets, drops surrounding emphasis, or scans quadratically.

## Known limitations

- Rendering is still synchronous; asynchronous rendering is deferred.
- A table cell mixing text and an image stays unbreakable and can overflow a
  narrow column; wrapping around images is deferred.
