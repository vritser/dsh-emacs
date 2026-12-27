# 231 — Replay animation and typing on the GUI event loop

Superseded by [235](235-foreground-stream-replay.md) for focus and typing checks.

## Background

The paired benchmark at `ab2f63c` drains callbacks synchronously.
That works for measuring the cost of rendering a reply. It removes
the delays that matter when measuring animation or typing.

## Decision

Keep the paired runner and add a GUI worker. Freeze Motion Line with
the client and run each side in a new graphical Emacs. Observe the GIF
index at mode-line evaluation, schedule self-inserts against fixed
deadlines and verify both the draft and the assistant reply.

## Why

At `4a0b6e4`, Motion Line already skipped drawing hidden loops. Counting
draws alone would miss the timer's effect on redisplay. Count window
callbacks while the chat is hidden, then check that the animation
advances again on return. Preserve the window's focus state during a
sample to avoid interrupting the user or mixing different conditions.

## Consequence

The [GUI replay](../docs/streaming-performance.md#motion-line-gui-replay)
uses the same paired verdicts as the offline suite. It is opt-in. Batch
tests cover the engine snapshot, cadence calculation and thresholds.

## Known limitations

The observations measure Emacs callbacks. A visible unfocused frame
can have different timing from a focused one. Synthetic input includes
timer delivery and command execution. No physical display or keyboard
latency is measured.
