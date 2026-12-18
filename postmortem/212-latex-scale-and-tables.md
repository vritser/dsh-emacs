# 212 — Live LaTeX rescale and image-aware tables

## Background

The LaTeX preview introduced in
[211](211-latex-math-rendering.md) renders math before tables. A formula
inside a table cell therefore carried a `display` image property, but the
table width pass measured the cell with `string-width` whenever it was ASCII
without a face — the raw `$...$` source length, not the image's rendered
width. Wide formulas overflowed their column and broke the borders. The
preview scale was also read once at render time, so changing
`dsh-emacs-markdown-latex-scale` had no effect on images already on screen.

## Decision

`dsh-emacs-markdown--table-measure-pixels` measures a cell run-by-run:
image runs use `image-size` for their real pixel width, and text runs keep
the existing pixel measurement. `--table-display-width` and
`--pad-table-string` route image-bearing cells through this path, and
`--table-wrap-text` treats an image cell as one atomic unit.

`dsh-emacs-markdown-latex-set-scale` sets the scale and
`dsh-emacs-markdown-latex-refresh` re-renders previews in the current buffer
in place, reusing the raw LaTeX source kept under each image. Previews inside
an already-rendered table are left for the next render of that message.

## Why

`image-size` gives the image's pixel size directly, avoiding a bet on whether
`window-text-pixel-size` measures an image `display` in an undisplayed
buffer. The raw source already survives under the image, so a refresh only
needs to re-run the fragment renderer — no resend. Re-flowing a table at a
new scale would require re-running the full Markdown pipeline with the
renderer's original parameters, which a standalone command does not own, so
refresh stops at prose previews.

## Consequence

Tables containing formulas now keep aligned borders. Two new commands
(`dsh-emacs-markdown-latex-set-scale`, `dsh-emacs-markdown-latex-refresh`)
let users rescale prose previews without resending.

## Known limitations

- `dsh-emacs-markdown-latex-refresh` does not re-flow tables, so a table
  formula keeps the column width from the scale that rendered it.
- Refresh recompiles each fragment synchronously via `latex` + `dvipng`.
- Mixed cells (image plus text) are measured by summing image and text runs;
  exact alignment depends on the fonts in the destination window.
