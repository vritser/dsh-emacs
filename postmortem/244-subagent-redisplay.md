# 244 — Keep child activity redraws local

## Background

At `cac6441`, [row updates](243-live-session-rows.md) limited work in the
session list. Even with the list hidden, a single child starting or stopping
still synchronized every chat, checked every child composer and requested
a mode-line refresh in every window. The parent also rebuilt the child
indicator while moving through unchanged history.

## Decision

Use the direct-child catalogs of open chats to route running changes to
the relevant mode lines. Keep the existing buffer-local refresh when
synchronizing activity. A timing change between idle and completed only
affects the list. Summary replacement, identity and connectivity changes
still check input availability.

## Why

The direct catalog determines which children the mode line counts, even
when a summary lacks a parent ID. Checking open chats avoids maintaining
a reverse index through cold reads and reconnects. Two running children
dropping to one still changes the tooltip while the activity clock keeps
running. The composer depends on the delegation chain and root Agent
availability, which a running flag cannot change.

## Consequence

The indicator reads the live summary index once per count. It builds the
label and count in one string, preserving the image and click target,
and resolves the pulse color only for animated frames. The
[GUI comparison](../docs/streaming-performance.md#chat-redisplay)
separates status traffic from moving through a quiet transcript.

## Known limitations

Each running update still checks the direct catalogs of open chats. A
visible list can require a second window to redraw. The client leaves
current-line highlighting, fonts and GC settings under user control.
