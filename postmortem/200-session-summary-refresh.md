# 200 — Give directory snapshots precedence over parent reads

## Background

At `18de556`, directory refresh and parent availability both read
`session/list`. The directory replayed live events over its snapshot.
Parent reads copied two revision counters from every subagent catalog.
Those counters captured live events but missed a new directory. An older
reply could reinsert a removed row or restore stale parent permissions.

## Decision

Apply both reads in the session coordinator. A successful directory
replacement retires older parent reads. Reconnect shares its directory
request with child chats. For a separate parent read, keep only changes
that arrive while it is outstanding. Use the cache read cleanup already
used for subagents in `3d3d0f5` for ordinary directory requests too.

## Why

A parent check needs two facts from each existing row. Replacing every
field would overwrite titles and model projections from the stream.
Running can change independently of availability, so a status update
protects only running. A new summary or removal wins for both. The pending
change table also identifies the read and expires with it. A temporary
session index avoids repeated linear scans without a second persistent
cache to maintain.

## Consequence

Open children reflect the directory after live changes replay. Session
events repaint the list once and update child views separately. Closing
the hidden cache buffer releases the refresh. See the [session tests](../test/dsh-test-session.el),
[reconnect tests](../test/dsh-test-connection.el) and
[0.9.0 fixes](../CHANGELOG.md).

## Known limitations

When the shared read fails, parent availability can remain unknown.
Input stays closed until a fresh summary confirms availability. The
existing manual refresh remains available.
