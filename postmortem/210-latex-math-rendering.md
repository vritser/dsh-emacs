# 210 — Render LaTeX math as images

## Background

The Markdown renderer in `dsh-emacs-markdown.el` is a from-scratch,
streaming-safe formatter that turns a closed set of CommonMark-ish
constructs into text properties. It recognizes emphasis, headers, inline
code, links, images, fenced blocks, tables and blockquotes, but knew
nothing about math, so an assistant reply containing `$...$` or `$$...$$`
showed the LaTeX source literally. Org mode users expect formulas to
preview as images.

## Decision

`dsh-emacs-markdown--math-fragments` finds complete inline (`$...$`,
`\(...\)`) and display (`$$...$$`, `\[...\]`, a small environment list)
fragments outside code and already-frozen ranges. The fragments join the
renderer's `avoid-ranges`, and are also used as prose-gap boundaries, so
emphasis cannot pair a delimiter inside math with one outside it. The
stream frontier backs off to an unclosed display opener, as it already
does for an open fence or table.

`dsh-emacs-markdown--render-latex` runs `latex` and `dvipng` for each
closed fragment, caches the PNG by a hash of source, foreground color and
DPI, and puts the image on the fragment's `display` text property while
keeping the raw source underneath and marking the range frozen. The
backend lives in `dsh-emacs-markdown.el`; `dsh-emacs-markdown-latex`
(default `t`), `dsh-emacs-markdown-latex-scale`,
`dsh-emacs-markdown-latex-toggle` and
`dsh-emacs-markdown-latex-clear-cache` are the public surface.

## Why

Reusing `org-create-formula-image` or AUCTeX preview would have avoided
writing the process plumbing, but couples dsh to org's unstable internals
and overlay model, while dsh renders with text properties. A Unicode
approximation needed no toolchain but cannot express fractions, sums or
integrals. Spawning `latex` + `dvipng` directly matches the existing
image-insertion pattern (create-image, `display`, frozen tag) and keeps
the feature self-contained.

## Consequence

Math now renders on graphical displays when `latex` and `dvipng` exist;
otherwise it stays raw. The raw text round-trips through copy and save.
Repeated formulas are cache hits. Existing Markdown passes skip math
ranges, including emphasis and table cell parsing.

## Known limitations

- Rendering is synchronous per closed fragment; a slow TeX run can delay a
  stream flush. An async process was deliberately deferred.
- Display math is not centered and does not reflow to the window width.
- PNG is the baseline; SVG is not used because Emacs 28.1 does not
  guarantee an SVG image backend.
- The toggle hides current previews but does not retroactively render
  fragments already visible when turned back on.
- Theme color is part of the cache key; changing faces leaves old images
  until the cache is cleared.
- Single-dollar detection uses spacing heuristics and can still misread
  unusual prose.
