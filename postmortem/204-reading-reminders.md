# 204 — Acknowledge only displayed completions

## Background

At `0fb72c8`, the session list knew whether a session was running. Host
`741a7ae1a5` also shares reading records between clients. A completion
can reach the core before the matching transcript reaches its chat.

## Decision

Use one `sessionStatus/follow` stream per core connection. Give it its own
stream ID check because an empty reading baseline is easy to confuse with
another directory baseline. Replace records on updates and discard them on
disconnect. The session list owns manual marks.

## Why

Receiving a status update proves only that a turn finished. A background
buffer or a window showing older history can receive that same update.
Automatic acknowledgement therefore waits for the corresponding turn end
and the transcript tail in the selected, focused window. Focus can arrive
after the window switch. The focus observer schedules the same visibility
check used for stream and window changes.

Automatic acknowledgements preserve manual reminders. Only the explicit
read command asks the Host to clear one. Sending the observed turn number
protects a newer completion arriving while the write is in flight.

## Consequence

Recents and workspace rows share a single reminder. The running dot takes
priority. A missing reading stream leaves session browsing available.
See [reading reminders](../docs/customization.md#reading-reminders), the
[session tests](../test/dsh-test-session.el) and [0.9.0 changes](../CHANGELOG.md).

## Known limitations

The Host retains these records in memory. A restart clears reminders.
Visibility is a proxy for reading. An unsuccessful automatic write is
reported and does not retry repeatedly against the same record.
