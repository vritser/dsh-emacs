# 228 — Replay each packed snapshot record once

## Background

The continuity checks from `de2dc5c` let a reconnect restore an active
reply. At `bf92d47`, events sent each string in a packed record through
live dispatch separately. A snapshot with thousands of small deltas
repeated that work and could leave text waiting for a live stream timer.

## Decision

Join the strings within each packed text or reasoning record in events.
Pass one delta with the record's block index to the existing renderer.
Keep raw chunks in order and take the next frame index from the host.

## Why

The host groups adjacent deltas from a single block. Joining across
records could lose a block boundary. Counting renderer calls would also
give the wrong index for the first live frame after a reconnect.

## Consequence

The [events tests](../test/dsh-test-events.el) cover replay before a
manual flush, empty runs, mixed blocks and the next live frame index.
The live stream and durable transcript use their existing paths.

## Known limitations

Each packed record requires a contiguous string. The renderer still
processes that string synchronously.
