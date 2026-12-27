# 229 — Pace chat reads after a complete WebSocket frame

## Background

The read timer introduced in `ce1ef7c` limits process-triggered redraws.
At `bf92d47`, the filter paused after every socket read. Receiving a
512 KiB frame in nine reads incurred eight waits before dispatch.

## Decision

Arm the existing 50 ms timer when the frame assembler has at least one
complete frame, just before dispatch. Keep the handshake and host channel
immediately readable.

## Why

The assembler already knows when input can be consumed. Reusing its
check preserves a single join for split payloads. Installing the timer
before dispatch lets a disconnect during dispatch cancel it safely.

## Consequence

The nine reads now trigger one pause. A complete frame followed by a
partial one still starts the timer. The [events tests](../test/dsh-test-events.el)
cover split headers, masks and payloads, host Ping handling, filter
restoration and disconnect cleanup.

## Known limitations

Each complete continuation or control frame counts even when the
logical message spans frames. Tiny socket reads can trigger more filter
callbacks while a frame is incomplete.
