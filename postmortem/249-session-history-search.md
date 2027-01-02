# 249 — Find sessions by title or conversation text

## Background

At `dc1eb45`, session pickers searched only the loaded directory.
dsh 0.4.0-rc.2 (`29eacede0b`) exposes indexed conversation excerpts
through [`session/searchStream`](../docs/rpc.md#streamed-history-search).
The first native reader waited for the final report before showing any
hits. Consult waited for a pause in typing before sending each query.

## Decision

The [history picker](../docs/customization.md#searching-session-history)
offers local matches first and appends new sessions as batches arrive.
Native completion opens on the first hit. Consult sends the first query
immediately and spaces later requests 100 ms apart by default.
The [`consult-buffer` source](../docs/customization.md#session-titles-in-consult)
searches cached session titles only.

## Why

Minibuffer search preserves the live session list. A separate command
keeps Consult's `#` prompt out of ordinary buffer switches. Waiting for
one native hit gives `RET` a useful default and avoids an empty picker.
Scheduling refreshes outside the socket reader lets adjacent batches
share a redraw.

The RPC accepts exclusions and continuation but has no page size field.
We tried five-hit pages and smaller SQLite verification windows at
server startup. Common queries returned their first hit sooner, but
fetching all 20 could take longer. The override also replaced the user's
SQLite search settings for every client sharing the server. We dropped
it and left page size and ranking under the server profile's control.

Continuations cannot speed up the first batch. They add another stream
to cancel and require tracking which page owns a late reply. We kept
one stream per query.

Limiting local matching to titles made matching excerpts disappear
on each keystroke until the next server batch. Consult now checks the
current excerpts when the query grows. A snippet covers only part of
the conversation, so the server still searches for new matches.

## Consequence

The [picker](../dsh-emacs-session.el) excludes local matches from the
request and keeps the first row per session so selection stays stable.
Common prefixes often reach the result limit on successive keystrokes.
The picker leaves the prompt clear so the user can keep typing.
Editing the query, selecting a hit or quitting cancels pending
work. See the [changelog](../CHANGELOG.md).

## Known limitations

The server can return all 20 hits in one batch, so the first remote hit
still depends on scan time. A scan can reach its limit with zero hits.
Some completion frontends cache candidates until the next edit. Hits
identify a session without a message position.
