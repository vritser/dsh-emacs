# 220 — Let the transcript own settled tool details

## Background

Commit `05c9428` deferred the formatting of folded tool cards
([153](153-lazy-tool-bodies.md)). Commit `0b6ada0` also deferred formatting
of call arguments. A long tool-heavy chat could still keep hundreds of
completed calls in the renderer's state table. Its trim threshold measures
visible characters, so a short header could keep a large result alive.

## Decision

Remove a call from tracking after the UI publishes its result. Keep calls
that still need a result and questions awaiting a late answer. A lazy card
shares its original input with the formatter for replacement results and
late approval details. A successful numbered read captures the validated
lines and footer fields. A terminal card captures a single output string
and the offset of its status suffix.

## Why

Removing a table reference alone saves little when the formatter shares
the same string. Two actual sources of duplication were file contents
present in both the raw envelope and numbered lines, and a second terminal
output string with the status suffix removed. Checking the read envelope
and validating line metadata at settlement lets the renderer choose a
single representation before the card is folded. Invalid or incomplete
reads still need their original output for the generic card.

## Consequence

The UI still formats detailed rows on demand and preserves folding across
replacement results. The active table can release a completed call even if
the transcript never reaches its trim threshold. Tests exercise 35 folded
results alongside one running tool, expansion after the read envelope has
changed, repeated results, late approvals and delayed answers.

## Known limitations

Each retained card needs enough data to expand. An expanded card can also
cache a formatted body at its current width. Transcript trimming measures
buffer size and does not impose a byte limit on these objects. Source reload
preserves existing closures and mode hooks as described in
[115](115-source-hot-reload.md). Restarting Emacs applies the new lifetimes
to every chat.
