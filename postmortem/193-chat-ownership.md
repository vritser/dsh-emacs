# 193 — Scope chat ownership to a usable connection and mode

## Background

At `b5d729b`, an explicit connect could accept a new chat before the
connection had finished initializing. Timeout cleanup then closed the draft.
At the other end of a chat's lifetime, switching to a different major mode
left a service owner on a buffer that could now contain unrelated work.

## Decision

Reject opening and creating chats during explicit initialization. Release
session identity when leaving chat mode and keep service ownership local to
the current major mode. See the [0.9.0 fixes](../CHANGELOG.md) and
[switching guide](../docs/server-switching.md).

## Why

Only a successful connection identifies a service ready to accept the
user's work. Transferring a pending draft across retries risks sending it
to a different service. An ordinary buffer needs no connection ownership
once its chat hooks have run.

## Consequence

Users retry the command after initialization. Ordinary first startup keeps
the editable draft workflow. The lifecycle tests in
`test/dsh-test-connection.el` cover both boundaries.

## Known limitations

There is no automatic replay of a rejected open or create command.
