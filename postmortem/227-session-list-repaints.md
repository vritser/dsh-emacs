# 227 — Repaint the session list on request

_Superseded by [242](242-hidden-session-list.md) for hidden lists._
_Superseded by [243](243-live-session-rows.md) for displayed row updates._

## Background

At `bf92d47`, every control projection triggered a full session list
repaint, even if only a chat's context meter changed. This also cancelled
the trailing activity repaint introduced in `a485893`.

## Decision

Let the projection batch remember whether a consumer requested a repaint.
Issue one request in the enclosing scope after the batch. A directory
refresh that finishes inside a projection must pass its request out too.

## Why

Only the consumers know which updates affect list rows. Skipping all
hidden buffers would leave titles stale when the user returns to the list.
Full directory and control baselines still repaint after replacement.

## Consequence

Chat-only projections leave the activity timer alone. The
[events tests](../test/dsh-test-events.el) check that a mixed batch
paints the final title once and that a nested refresh remains visible.

## Known limitations

A requested repaint still renders the full list, including hidden rows.
