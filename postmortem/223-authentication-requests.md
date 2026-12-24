# 223 — Share HTTP reads while keeping credential selection explicit

## Background

Plain HTTP probes and token exchange (`75fa745`) used three socket loops.
Draft readiness (`63293e8`) and explicit connection (`0cfdd93`) each parsed
cookies across the whole reply. A body line resembling a cookie could
make a redirect look like successful authentication.

## Decision

Use one plain HTTP reader with a short status-line wait for probes and
a complete header wait for cookie exchange. Use one asynchronous GET
operation for readiness and explicit connection, with credentials supplied
by the caller. All exchanges read cookies within the HTTP headers.

## Why

Scanning just the new bytes plus the possible split delimiter avoids
copying the response on every poll. Capturing the endpoint in the calling
buffer keeps a buffer-local URL authoritative for both socket and Host.
Asynchronous callers share request cleanup and success criteria. They
need separate rules for retry, startup, saved tokens and cancellation.
An explicit connection must never inherit the draft's saved credentials.

## Consequence

The callback receives a result after the response buffer is released.
A refused cleanup remains owned for disconnect to retry. Tests cover
split headers, an actual loopback redirect, local endpoint selection,
body text disguised as a cookie and a refused buffer kill.

## Known limitations

TLS still uses Emacs URL retrieval. Readiness can start a local server
and ask for a launch token. Explicit connection retains its bounded
initialization and generation checks.
