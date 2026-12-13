# 202 — Bind manual continuation to the failed turn

## Background

At `0fb72c8`, the client could show a failed attempt but had no way to
request manual continuation. Host `741a7ae1a5` publishes the eligible
failure sequence from the entire session log. An error card alone cannot
establish eligibility, especially after paging or reconnecting.

## Decision

Use a separate action on the matching error row and a named chat command.
Preserve the server's failure sequence alongside its publication sequence.
Submit an empty queued prompt with a fresh request ID through the existing
prompt coordinator. Leave staged files, drafts and ordinary send keys alone.

## Why

The control and transcript streams can arrive in either order. Binding
the button to one failure prevents it from continuing a later turn after
the user moves through history. A newer snapshot can clear the action even
when the error remains visible.

The prompt coordinator already handles stream confirmation before a lost
HTTP reply, as documented in [199](199-prompt-confirmation.md). Reusing
that tracking also blocks repeated clicks during submission. An empty
retry is a service record and belongs outside human input recall.

## Consequence

The [input tests](../test/dsh-test-input.el) cover both arrival orders,
admission guards, rejection and late replies. The [event tests](../test/dsh-test-events.el)
cover removal and core loss. The [0.9.0 changes](../CHANGELOG.md) describe
the action. A local provider probe verified recovery from a truncated
stream on a real dsh 0.3.0-alpha.1 host.

## Known limitations

The host can reject a request when another client has already acted.
Continuation starts a new model request. The model can repeat tool calls
and the provider can charge for retained context.
