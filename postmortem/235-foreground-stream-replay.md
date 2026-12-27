# 235 — Measure the foreground stream and avoid repeated rendering work

## Background

The GUI worker from `ae62de3` preserved the initial focus state. That
allowed a visible background window to enter a comparison. At `4ec9cc0`
the slowest key could disappear from the per-run P95 of 28 keys. The
[rendering investigation](234-stream-rendering-costs.md) also found that
allocation and time to the first chunk needed separate measurements.

## Decision

Require visible, focused frames for both sides of the [GUI replay](../docs/streaming-performance.md#motion-line-gui-replay).
Keep the scheduled deadline, enqueue, pre-command and post-command times
for each key. Check slow-key frequency, first chunk, allocation and GC
alongside the existing paired timings. Pool keys across six runs as a
second check. A pooled outlier can flag uncertainty. Only repeated slow
pairs can establish a regression.

Let the renderer follow the viewport once per visible batch. Decode
live chunks with the turn/step key from their attempt. Keep durable
event sequencing at dispatch and the watchdog on the live path.
Update a folded Thinking preview incrementally, keeping incomplete
lines across flushes and assembling the whole body on demand.
Reuse the caption's RGB values while the frame and foregrounds match.
Reuse the styled clock for one elapsed second and face. Decorate the
copy supplied by Motion Line and keep the stats inputs in one vector.

## Why

An incoming delta may only enqueue work. Recentring at dispatch then
duplicates a first paint or moves the viewport before anything changes.
Rebuilding a durable event for each live delta repeats decoding without
adding a sequence number. In a long open paragraph the previous preview
read the entire accumulated body at each flush. An 850-character input
fed 16,915 characters into the scanner. It now feeds 850.
The mode line can read a frame several times before the next tick.
The last clock and palette suffice, so neither cache grows with the
duration of the turn. The GIF indices and animation deadlines stay intact.

## Consequence

The GUI worker takes focus. Capture a new baseline with the matching
driver and leave the window selected. Record each optimization against
the immediately preceding source snapshot with Motion Line held fixed.
Tests cover the draft, follow count, event anchor, chunk identity, split
paragraphs and exact key timing sums.

On macOS Emacs 31.1.50, six pairs of 1,200 live reasoning deltas
and 400 synchronous flushes reduced median time from 903.54 ms to
129.22 ms and collections from 67 to 8. Each run checked the folded
label and all 72,018 characters after expansion. Two pairs exceeded
the typing P95 tolerance in each direction, leaving typing inconclusive.

With all four changes against the starting tree, the median of six
per-run typing P95s fell from 19.78 to 10.10 ms. Five pairs cleared
the improvement threshold. Pooled P95 fell from 21.03 to 11.11 ms,
with 9 and 7 slow keys out of 168. Typing CPU exceeded tolerance
in two pairs, so the overall result remained inconclusive. A separate
GC trace on the chunk change found that all five slow keys after the
first in their respective runs overlapped collections.

## Known limitations

The samples time Emacs callbacks. A slow first glyph lookup can delay
the first key. Saving allocations can shift when collection coincides
with input. A drop in cons cells alone cannot establish faster typing.
Expanded reasoning still needs the full body. The folded-preview stress
test measures synchronous flushes separately from display timing.
