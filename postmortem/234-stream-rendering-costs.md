# 234 — Reduce allocations while displaying a live reply

## Background

The GUI replay introduced in `ae62de3` kept exposing slow keys after
the static-frame holds in `861e913`. At `4ec9cc0`, the first Chinese
delta could spend over 130 ms inside the first `recenter`. Subsequent
delays overlapped garbage collection. Ordinary prose went through the
full Markdown passes, and every mode-line read copied the highlighted
caption several times.

## Decision

Skip the markup passes only for a conservative subset of streaming
prose. Examine the whole unstable tail, including an incomplete line.
Keep the face, paste and watermark passes shared. Preserve the existing
parser for pending structures, resources, possible paths and final
reconciliation. Keep [bounded formatting](036-bounded-stream-markdown.md)
and [native viewport following](037-streaming-display-cpu.md).

Join the activity and statistics in one pass and count running children
only for populated catalogs. Interpolate the two letters nearest the
highlight center, keeping the same peak and midpoint intensities. Keep
the GIF, clocks, three-second cycle and hidden-buffer behavior.

## Why

The first candidate retained the wider sweep. In the staggered comparison,
five of six pairs exceeded the frame gap tolerance during animation alone.
Two additional traces showed a collection overlapping each of the two
longest gaps in the moving frames. A narrower sweep avoids repeatedly
drawing four different foregrounds. It keeps the animation clock independent
of stream traffic. Raising the global GC threshold or skipping the input
visibility check would affect unrelated editing or history navigation.

## Consequence

The [replay](../docs/streaming-performance.md#motion-line-gui-replay) now
retains allocation, GC and first-delta timings for each typing sample.
The paired regression rules are unchanged. Tests check partial Markdown,
image-path detection, display spaces, mouse properties, color falloff and
sample integrity.

In six paired offline replays the 240-delta stream took 19.51 → 15.05 ms
and allocated 296,395 → 188,564 cons cells. With a fixed Motion Line
checkout and foreground GUI, the typing phase dropped from eight to five
collections. Across six standard and six staggered pairs, keys over 20 ms
after the first fell from 24 to 8. All eight overlapped GC. Both animation
comparisons passed, but two staggered pairs exceeded the key latency
tolerance in the slower direction. The input result remains inconclusive.

## Known limitations

On this macOS Emacs Plus 31.1.50 build the frame transparency patch reads
`ns-alpha-elements` while drawing glyphs. Reading that parameter allocated
136 cons cells with 68 frame parameters and 138 with 69. This is specific
to the build. Font fallback is also a separate cost. The same Han font
selected explicitly avoided the long first lookup in an isolated frame.
Preloading it merely shifted work into startup. The client leaves font
selection and GC policy to the user's Emacs.
