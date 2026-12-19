# 214 — Record inline code spans during link scanning

## Background

At `0c1de78`, finding a backtick while looking for links caused a scan
of the rest of the line. The renderer then searched for code again
before and after emphasis edits. Removing a link destination could bring
unrelated backtick runs together and change which delimiters matched.

## Decision

Record code spans and their delimiter widths while scanning links and
images. Keep the body in place when stripping heading prefixes and
emphasis delimiters. Reuse the fence markers to advance the streaming
watermark.

## Why

Only the original text shows where a link label ends. Markers preserve
that boundary through later edits. The renderer still releases resolved
link markers before emphasis edits as described in
[171](171-markdown-marker-lifetime.md) and skips plain runs as described
in [172](172-resource-scan-prefilter.md).

## Consequence

For one linked heading and a line with three code spans and bold text,
the renderer now reads each span once. It checks fences once instead of
twice and collects frozen ranges once instead of three times.

On macOS Emacs 31.1.50, rendering 100 copies of this sample took
11.30–11.98 ms at `0c1de78` and 8.77–8.86 ms with the change. Each range
covers two 15-run medians in reverse order using interpreted source.

## Known limitations

These timings cover batch conversion only. An unfinished streaming line
can still be visited again when the next chunk arrives.
