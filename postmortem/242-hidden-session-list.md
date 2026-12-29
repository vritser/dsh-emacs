# 242 — Defer hidden session list updates

_Superseded by [243](243-live-session-rows.md) for displayed row updates._

## Background

At `dfe1b23`, [227](227-session-list-repaints.md) limited each projection
batch to one list repaint. A child reporting usage or elapsed time still
requested a repaint every batch. The visual cache from
[106](106-session-row-cache.md) saves layout work, but each repaint still
builds a temporary list and republishes row properties. This work interrupted
navigation in the parent chat even after the list window had closed.

## Decision

Keep applying host changes immediately. Defer the view update while no
window displays the list. The next redisplay, list command or explicit
render consumes the pending work once. Keep usage and timing samples in
the subagent store and notify views only when timing changes the displayed
activity. Catalog, identity and read-state changes still notify views.

## Why

The host cache already holds the latest data. Replaying a queue of missed
paints would rebuild intermediate states that nobody saw. Buffer-local
hooks cover a plain buffer switch and queued commands that arrive before
redisplay. They also disappear on mode change or buffer death. Rechecking
the window when a trailing timer fires covers a list hidden during a burst.

The subagent store knows which updates only affect on-demand details.
Keeping the sequence checks there protects against stale replies. A cold
read can settle a loading notice even when a newer live update has already
supplied every display field.

## Consequence

The [comparison](../docs/streaming-performance.md#session-list-updates-during-subagent-work)
measures projection batches and the cost of returning to the list. The
session and subagent tests cover both return paths, mixed updates, running
status precedence and completion of cold reads.

## Known limitations

A displayed list still rebuilds all rows for a changed title. A window
on another frame counts as displayed even when that frame is iconified.
