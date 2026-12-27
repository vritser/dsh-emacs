# 230 — Relogin retires the stale event peer

## Background

A `$events` clientId belongs to the login Peer that opened the core mux
socket.  `$events/result` accepts an answer only from that same Peer
(`docs/rpc.md` §1.3): any other cookie, including a fresh login cookie,
receives `gateway/interactions-forbidden` — "Remote event result belongs
to another Peer".

The client shares one browser-session cookie between HTTP and the core
socket.  After a 401 clears it, the next token exchange mints a cookie for
a new login Peer, but the existing core socket is still attached to the
old Peer and its old clientId.  Pending approvals then fail on submit even
though the session and the task are fine.  The existing generation
retirement (`f4f51dd`) handled a lost socket or a new `ready`; here no
socket loss or `ready` happened, so it could not help.

## Decision

Treat both a 401 cookie drop and a `gateway/interactions-forbidden`
`$events/result` reply as a stale core Peer.
`dsh-emacs-events--host-retire-stale-peer` retires that stream through
the normal `dsh-emacs-events--host-lost` path:
the old clientId and queued waterfalls are cleared and a core reconnect is
scheduled.  The next handshake uses the current cookie, gets a fresh
clientId and receives DSH's re-delivered pending waterfalls.

## Why

The server owns the clientId-to-Peer relation, so no response can repair
it with the old clientId.  A full core reconnect is the existing tested
generation-rotation path, and DSH keeps a pending waterfall until a new
`$events` stream takes it.  Retiring on 401 prevents the mismatch;
retiring on the forbidden reply recovers a session that is already in it.
Re-sending or mutating a rejected answer is deliberately not attempted:
the new generation's card already carries the same request for the user
to confirm again.

## Consequence

After cookie reauthentication, pending questions and approvals are briefly
replaced by a fresh generation under the new login Peer.  The recovery
message is `dsh: event connection expired; reconnecting`.  The same
rebound applies when the server first reports the peer mismatch at submit
time.  No protocol or public interface changes.

## Follow-up: a live socket must beat the probe

The first version still looped in a real approval test.  After the
forbidden reply the stream reconnected, and the session-list callback
then called `dsh-emacs-list-workspaces' → `dsh-emacs-server-ensure'.
The alive cache had expired, so the HTTP probe returned nil once; the
ensuing `dsh-emacs-server-start' reset the cookie and minted yet another
login Peer.  The next answer was forbidden again.

A connected core event socket now proves reachability before the probe,
so reconnecting cannot restart the server or rotate the login identity.
The new unit test pins this precedence.

## Known limitations

The reconnect relies on the existing cookie transaction and the configured
launch token.  If reauthentication itself fails, the ordinary connection
recovery and authentication errors apply.  dsh-emacs still uses the shared
browser-cookie login flow rather than an independent API Peer connection.
