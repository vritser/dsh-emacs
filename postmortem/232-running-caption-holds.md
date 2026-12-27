# 232 — Let the whale skip unchanged frames

## Background

At `d29cdef` with Motion Line `4a0b6e4`, the whale woke Emacs even
during identical frames. The experiment in `a2e4996` tried sharing
wakeups with the stream. Real socket input varied too much to provide
a reliable animation clock.

## Decision

Use the optional `motion-line-hold` hint for still portions of the
three-second loop and for terminal dots. Limit each wait by the time
left until the next caption or step clock update. Leave scheduling
and visibility decisions to Motion Line.

## Why

The renderer knows when the whale image, caption and clocks can change.
Only the engine sees the other animations sharing its timer. A slower
global interval would affect moving frames and unrelated slots.

Checking whether an animation is playing before stopping it would leave
a paused slot and its hooks behind. The client still releases the slot
unconditionally. The engine can skip work when the slot is absent.

## Consequence

[Mode-line tests](../test/dsh-test-modeline.el) check the identical GIF
masks, clock boundaries and paused-slot cleanup. Older engines and the
static fallback remain usable. The [GUI replay](../docs/streaming-performance.md#motion-line-gui-replay)
measures visible playback and hidden work separately.

## Known limitations

Holds depend on the embedded artwork and highlight timing. Recheck the
mask ranges after changing either. Fewer wakeups while hidden do not
establish faster typing in a visible chat.
