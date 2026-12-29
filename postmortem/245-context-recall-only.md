# 245 — Keep session recall in the transcript

## Background

[Decision 225](225-context-injection-rows.md) shipped in `a90ff03`.
By `4a7cf27`, every background context update could add a line between
tool results. Model-only compaction checkpoints also appeared as new
input until the completed turn folded them away.

## Decision

Keep the expandable **Context recall** row for session references.
Consume ordinary context updates without adding transcript rows. Skip
model-only replacements before classifying input.

## Why

Readers can use recall to check which material a referenced session
contributed. Repeated clock, catalog and runtime updates interrupt the
sequence of tools and replies. Filtering only checkpoints would still
leave those updates in the transcript. A display option would keep two
rendering paths for a feature we chose to remove.

## Consequence

The renderer uses the existing decoded session references for the recall
title. It no longer needs a producer label for every message. New inputs
still count toward wake attribution, and replacements advance the replay
cursor without consuming an input slot. Goal, retry, wake and skill
presentation stays intact. See the [changelog](../CHANGELOG.md).

## Known limitations

The chat no longer shows which instruction files or runtime snapshots
the host injected. Rows already in an open buffer remain until its
transcript is rebuilt.
