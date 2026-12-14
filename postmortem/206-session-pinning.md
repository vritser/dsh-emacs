# 206 — Shared session pins

## Background

At `a55f874` the list offered [Recents](154-session-recents.md) and
[workspace navigation](157-session-jump-target.md). A quiet session could
drop out of Recents even when the user had pinned it in Web. Commit
`1a12a1d` established ordered replay of workspace replacements during refresh.

## Decision

Use `p` to pin or unpin a top-level session. Show Pinned above Recents and
mark pins first in their workspaces by default. Allow either view alone or
both hidden. Give each visible session at most one shortcut, preserving its
workspace row. Apply the Recents limit after selecting pinned shortcuts.

## Why

The global group keeps pins reachable with folded projects. Workspace
ordering keeps them reachable under a filter. Reusing shortcut row identity
and workspace metadata preserves child navigation, folding and row commands.
Moving up remains available on `k` and `C-p`.

The server supplies a complete pin order shared with Web. A delayed HTTP
reply can trail another client's change. Applying only the workspace stream
keeps pin order consistent across live updates, refreshes and reconnects.

## Consequence

The default jump prefers either shortcut. The workspace preference skips
both. With a shortcut visible in the destination group, point follows the
session between Recents and Pinned. See the [changelog](../CHANGELOG.md#090---unreleased).

## Known limitations

Pinning requires a ready directory stream. The server determines pin order.
Frames without SVG support use a short text label.
