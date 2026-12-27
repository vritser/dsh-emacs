# 237 — Recover a rejected login when opening or refreshing the list

## Background

The token prompt in `75fa745` runs before a request. A cached cookie skips
that check. A later 401 retires the old login and event stream (`d29cdef`),
but the list callback saw only a failed read. Reopening could reuse rows
from the old login indefinitely because of the live-list optimization
in `139fb75`.

Cold entry could fail earlier. The raw HTTP reader from `14ee24b` gave
Emacs the response buffer as its process buffer. When a reply and EOF
arrived in one poll, the default sentinel inserted a close notice before
the status line. The probe missed the 401 and started a second local
server, which failed because the port was occupied. Refreshing with
`g` could succeed when the next probe saw the status line first.

## Decision

Let the latest foreground list read renew authentication and retry once.
Keep the 401 indication local to the response callback. A reachable
server with stale or failed list state gets a fresh read on open.
Give the raw socket no process buffer. Its filter owns the response bytes.

## Why

The command knows when the user wants a list. A general transport retry
could interrupt typing during a reconnect or repeat a write. The server
already knows which cookie was rejected and whether a newer connection
owns the endpoint. The 401 itself establishes the need for authentication
even when the plain HTTP probe is unavailable.

Keeping process notices out of HTTP data lets the parser continue to
require a status line at the start. Searching the body for a status
would let unrelated text determine whether to launch a server.

## Consequence

The default connection can reuse or update its saved token (`687482c`).
Explicit connections retain their credential isolation (`0cfdd93`).
Healthy lists still open locally, and cached rows remain available offline.
The regression tests cover cancellation, late replies and a second 401.

## Known limitations

An active minibuffer takes precedence over a new token prompt. After
cancelling or entering an invalid token, the user can press `g` again.
The normal event-stream baseline can still request a fresh snapshot
after the login changes.
