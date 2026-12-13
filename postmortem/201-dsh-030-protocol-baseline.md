# 201 — Target dsh 0.3.0-alpha.1

## Background

At `0fb72c8`, both model pickers and both child stop commands used routes
removed by upstream `741a7ae1a5`. The client also assumed a single kind of
session origin, a live direct parent and an available default preset.

## Decision

Use the [new routes](../docs/rpc.md#08-030-migration) and pin the optional
CLI install to the tested tag. Keep direct-parent addressing for history.
For input, follow delegation links to the root and require confirmed
availability. Leave side sessions outside the main list and show rewind
replacements as ordinary sessions.

Keep the one automatic fallback for a stale preset from
[156](156-preset-fallback-on-create.md). If the host has no default, save
the returned choices on the draft and let the next manual retry prompt.

## Why

The host can restore an inactive intermediate agent. Only delegation links
identify the root responsible for a child. A side conversation can itself
be a root. History still identifies the exact creator, while user controls
authorize the target child directly. Trying an older write after a failed
request would risk repeating an accepted action.

An asynchronous create failure can arrive while the user is editing a
different buffer. Prompting on retry keeps the picker with the draft and
allows cancellation before a new request.

## Consequence

See the [0.9.0 changes](../CHANGELOG.md) and
[verification scope](../docs/rpc.md#13-client-adoption-for-030).
The implementation follows `0fb72c8` and retains the summary refresh
ordering from [200](200-session-summary-refresh.md).

## Known limitations

An incomplete or cyclic delegation chain leaves input pending. The picker
can offer only the preset IDs reported by the host. The installer does
not replace an existing CLI.
