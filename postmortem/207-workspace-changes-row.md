# 207 — Render the Host's workspace-change summary

_File links and diff availability superseded by [240](240-native-turn-diff.md)._

## Background

`workspace/changes` is a durable session event appended when a turn changes
workspace files; it carries only `{turn}`, and the Host serves the summary
through an authenticated `GET /api/changes.summary?sessionId&seq` route
(`dsh-workspace-changes`). dsh web renders the summary as a turn-tail
`ChangedFiles` card.

[Postmortem 041](041-deliverables-row.md) deliberately rejected a
**client-side** "Files changed" row: that design folded successful
`write`/`edit` calls, duplicated the tool cards already in the transcript,
and had no authoritative file list. The Host summary did not exist in the
client's vocabulary at that time, and [web-folding](../docs/web-folding.md) recorded
the missing card as a known difference.

## Decision

Consume `workspace/changes` and render the Host summary as a collapsed
turn-tail `Changed files · N files  +A -D` row.

- Protocol decodes the announcing event (`seq`, `turn`) and the summary JSON
  (`turn`, `cwd`, `total`, `added`, `deleted`, `files[]`); each file keeps
  `path`, `display`, counts and the `binary`/`oversized` refusals.
- A small authenticated `GET` helper in the server module owns the HTTP
  transport. The renderer owns the buffer-local announcement state, summary
  cache and row.
- The latest announcement per turn wins. All turn-tail rows share one
  insertion layer: the durable event sequence orders them and the reply footer
  stays last, so a summary that arrives after `turn/end` inserts at its
  sequence position. A summary the Host no longer serves removes the row.
- File lines use the existing reference-file link, with the summary `cwd`
  resolving the click target; `binary`/`oversized` replace the line counts.
- `dsh-emacs-show-workspace-changes` (default `t`) gates the fetch and row.
- A 404 summary is a normal "Session gone" answer: it deletes the row without
  a message.  Other HTTP failures keep their diagnostics.
  The event is consumed either way.

The row does not fetch or display per-file diffs and has no hover preview.
Clicking a path opens the file; the diff review is a later feature.

## Why

The Host summary is authoritative and broader than the rejected client-side
fold: it includes files changed by commands, deletions and renames, and it
carries line totals. It is not a duplicate of the `write`/`edit` cards because
it reports the recorded workspace result, including changes those cards never
saw.

The record is the same one dsh web uses, so both clients agree on the file
list, counts and the turn that announced it. Fetching once per announcement
and caching by sequence keeps replay and reconnect cheap; keying the row by
turn makes a superseding announcement update the existing row instead of
stacking another.

A dedicated row, rather than folding it into `Deliverables`, keeps the two
Host concepts distinct: `present` is an explicit delivery, a workspace change
is a recorded side effect. The green deliverables row and the neutral/purple
changed-files row can coexist without one implying the other.

## Consequence

A turn whose Host recorded changes ends with one collapsed `Changed files`
row. It shares the turn-tail insertion layer with Deliverables: the durable
event sequence decides their order, the earliest row owns the group's leading
blank, and the reply footer stays last, so a late summary is inserted at its
sequence position instead of below the tail.
Expanding the row lists one clickable path per file with `+A -D` (or
`binary`/`oversized`).
The new option, protocol decoders, HTTP GET helper and render tests are in
`dsh-emacs-protocol.el`, `dsh-emacs-server.el` and `dsh-emacs-render.el`.
Docs touched: CHANGELOG, `docs/rpc.md`, `docs/architecture.md`,
`docs/customization.md`, `docs/ui-styling.md`, `docs/web-folding.md`.

This supersedes the "Only explicit `present` deliveries produce a row"
limitation in record 041 and lifts the `ChangedFiles` difference recorded in
web-folding.

## Known limitations

- There is no per-file diff review or hover preview like web's sidebar; a row
  opens the file in an Emacs buffer.
- The row appears only when the Host still serves the summary (live session or
  its recorded transcript); a disposed Session's row is absent, not cached.
- A remote-Host path that is not mounted locally opens with the existing
  "Reference file not found locally" error.
- No native "open in Finder" action.
