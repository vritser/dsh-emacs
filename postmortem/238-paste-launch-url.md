# 238 — Paste a dsh launch URL at the authentication prompt

## Background

The server prints a launch URL. The cookie exchange in `75fa745` could
read its query when configured as a base URL, but interactive readers
treated the entire paste as a token. The saved value from `687482c` also
left a stale token in the input field after a restart.

## Decision

Use one empty launch-token reader for foreground authentication, draft
readiness and reconnect. A list refresh can accept another endpoint.
Reconnecting keeps the original target for the entire attempt.
`C-u M-x dsh-emacs` takes a full URL before any default-server probe.
Keep automatic startup on the local branch of list readiness.

## Why

Extracting a token and sending it to the previous host would disclose a
different server's credential. The list is a safe place to choose a host.
A draft already belongs to its original service. Keeping reconnect on
one server avoids transferring a pending callback to a second connection.
The explicit lifecycle from `0cfdd93` protects unsent input, retires old
buffers and isolates the new credentials. Disconnect must run after the
HTTP callback returns, and a newer list refresh can supersede the request
before then.

## Consequence

The default login still saves a working token. A switch uses the clean
destination address and a separate credential for that attempt. An
unreachable remote address no longer leads the list to launch a local CLI.

## Known limitations

An address copied on the far side of an SSH tunnel may differ from the
forwarded address in Emacs. Pasting just the token keeps the current
address. A new service needs a root launch URL because the WebSocket
handshake uses the root API path. Once disconnect succeeds, failure to
connect leaves the new endpoint selected for retry.
