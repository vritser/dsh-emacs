# 195 — Match overlapping submissions to inbox items

## Background

Commit `1e9d719` tied preview cleanup to the local request ID. At
`6045ba5`, two submissions could still reach an empty inbox before either
appeared in the mirror. The first empty projection after a splice ended
suppression for both. The second message could then flash as queued and
running.

## Decision

Match the prompt's `request.requestId` to `message.source.rpcId` in the
inbox projection. Keep the preview and timer with that request. Once
confirmed, follow the host item ID through edits and removal. Queue
actions require that host ID.

## Why

At `6045ba5` the queue decoder retained only the source kind. The
[dsh session controller](https://github.com/deepseek-ai/deepseek-harness/blob/dsh-v0.2.2-rc.5/packages/api/session-controller/src/index.ts)
also records the caller's prompt ID. A live 0.2.2-rc.5 session confirmed
that the inbox echoed it separately from the queue item ID.

Counting empty frames cannot distinguish a baseline from a claim. Matching
text fails when another client sends the same message or two identical
prompts arrive in reverse order. The echoed ID survives both cases.

## Consequence

Each claim retires only its own request. Other items in the same frame
keep their feedback. The [queue tests](../test/dsh-test-queue.el) cover
repeated and batched snapshots, reversed identical prompts, foreign
messages and edits after confirmation. See the [0.9.0 fixes](../CHANGELOG.md).

## Known limitations

If the client misses the splice or the message lacks a prompt ID, the
request expires after two seconds. The message still appears in the host
mirror and cannot confirm a preview by text alone.
