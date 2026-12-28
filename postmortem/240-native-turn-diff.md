# 240 — View recorded changes in Emacs Diff mode

## Background

The [workspace summary](207-workspace-changes-row.md) introduced in
`d6458f6` linked each path to the current file. Later edits could hide
what the turn changed, and a deleted file could already be gone.

## Decision

Open the Host's recorded comparison in a read-only `diff-mode` buffer.
The **Edited N files** title toggles the list. **View changes** follows
the line totals and opens the whole turn. Selecting a text path opens
only that file's diff.

## Why

The session and event sequence identify the comparison even after a
later announcement for the same turn. The original file index identifies
files with identical labels and lets a file link skip unrelated requests.
Whole-turn requests run serially so the first patch is readable while
the rest arrive in order. Skipped entries retain their indices.

Emacs already handles hunk boundaries, highlighting, source navigation
and user bindings. A separate mode needed different keymap overrides
across Emacs versions. Unified headers and the recorded working directory
let ordinary Diff commands work for both turn and local patches.

## Consequence

Reopening a selection reuses its buffer. Both links share one buffer
when the summary lists a single text file. Refreshing with `g` keeps
the selection and discards stale responses. The
[context commands](239-editor-context.md) quote a selection, hunk or file
into the originating chat. Viewing or quoting a patch never applies it.

## Known limitations

Binary and oversized paths open the local file directly. Source visits
from hunks also depend on the current filesystem. On multi-file turns,
the whole-turn and single-file views fetch their comparisons separately.
