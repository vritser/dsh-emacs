# 226 — Keep a runnable baseline for streaming comparisons

## Background

At `bf92d47`, [105](105-render-work-reports.md) could isolate synchronous
buffer work. Its fragment probe finishes a nearby stream write before
starting the clock. That leaves follow replay and socket dispatch outside
the measurement. Experiments on `f4ae099` stored in `a2e4996` also showed
that reloading identical sources from several directories in one Emacs
retained old definitions and materially lengthened GC pauses.

## Decision

Freeze an interpreted source copy with a checked sample. During comparison,
run the same offline worker against each side in fresh Emacs processes, in
balanced order. Give each workload its own correctness checks, work counts
and cost limits. Keep raw paired results alongside the verdict.

## Why

A stored timing alone cannot control for today's machine load. A source
copy also works for uncommitted changes and lets both sides pay the same
startup costs outside the clock. Separate the worker, which requires the
selected DSH package, from the driver, which must never load either tree.

Forcing callbacks makes replay fast and repeatable but risks completing
work the client would have lost. Verify that a complete read actually
paused the filter and that deferred text owns a scheduled flush before
advancing either callback. Include the final write and pending Markdown
so postponing work cannot win by moving it outside the sample.

## Consequence

The [benchmark](../docs/streaming-performance.md#offline-performance-checks)
uses Emacs alone. CI exercises the fixtures and decision rules. Paired
timing is opt-in. A regression cannot be cancelled by another scenario's
speedup, and mixed results can be reported as inconclusive.

## Known limitations

Six pairs provide a repeatability check, without a statistical confidence
guarantee. A local pipe and synchronous draining leave network delays,
foreground typing, wrapping and Motion Line playback to separate GUI
experiments. The baseline stores executable sources and must be trusted.
