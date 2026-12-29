# 243 — Update displayed session rows by identity

## Background

The coalescing window in `dfe1b23` and the deferred updates in
[242](242-hidden-session-list.md) reduce the number of list renders.
In a split window each remaining status repaint still rebuilt a complete
source and republished every property. A 607-line list took 601 row visits
for a single change to a child and its parent. Most of the measured time
went to garbage collection.

## Decision

The event handler collects session IDs across projections and coalesced repaints.
A full request wins over row requests, including when a synchronous
projection overtakes a pending reorder. The list keeps its existing focus
index as start markers and uses the same row builder and reconciler on
each affected line. It merges updated visuals only after all copies succeed.

## Why

Row IDs already distinguish shortcut copies. Markers follow changes in
character count, including equal-width replacements involving CJK text.
The row's workspace and parent metadata remain valid while membership
and ordering stay fixed. Rebuilding the row from the directory refreshes
the command target even when the text stays identical. A separate rendering
path for dots and titles would duplicate the status rules and property
handling. A changed catalog can invalidate that metadata or the whole
subtree, so it still needs full reconciliation.

## Consequence

Child status updates include the direct parent even when folded. Activity
timestamps cannot move a child in its catalog. In the list a
line break in a title is displayed as a space so one update cannot leave
a second line behind. An invalid index, pending reveal or change to blank
session visibility triggers a full render.

The [measurements](../docs/streaming-performance.md#incremental-session-rows)
cover GUI navigation and row visits. The render report compares a full
title repaint with a one-row repaint using the same directory.

## Known limitations

Each displayed row retains one marker. Relative times on untouched rows
advance on their next update or full render. Top-level activity can reorder
rows within groups and still uses a full render. A child summary without
a parent ID requires a lookup in the cached catalogs.
