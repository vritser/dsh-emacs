# 205 — Show recorded changes for multi-file patches

## Background

At `e622c30`, the activity summary counted `apply_patch` as editing files,
but the expanded row printed generic input and output. Upstream enabled
the tool by default alongside `edit` in the [RC source](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.3.0-rc.1/docs/upgrade-guide/v0.2.3-alpha.2/apply-patch-default-on/guide.md).

## Decision

Use the existing [diff card](045-read-and-diff-tool-cards.md) for a
successful patch with valid recorded hunks. Show a path or distinct file
count in the header. Defer line alignment and totals until expansion,
following [153](153-lazy-tool-bodies.md).

## Why

A patch can touch several files, and its input describes proposed edits.
The result already records applied changes by path. Using those hunks
avoids parsing a second patch language and keeps failed calls readable.

## Consequence

The [tool tests](../test/dsh-test-tools.el) cover repeated paths,
multi-file totals and diagnostic fallbacks. The [changelog](../CHANGELOG.md)
describes how to open the card.

## Known limitations

The totals cover one tool result. Later edits in the same turn may change
the same lines again.
