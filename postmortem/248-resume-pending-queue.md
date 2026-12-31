# 248 — Resume pending messages in place

## Background

At `43653c6`, sending a queued message while idle removed it before
submitting its text as a new prompt. That could move it behind later
messages. Because the preview omitted attachment data, the client
[refused non-text messages](102-confirmed-queue-actions.md). Commit
`6045ba5` recorded the text in input history for recovery if the second
request failed.

## Decision

The [queue owner](../dsh-emacs-queue.el) validates the selected item and
uses `session/resumeQueue` while idle. The request identifies the session
alone. During a turn, `session/updateQueue` still steers a queued item by
ID and an existing steer stays in place. Both controls share this decision.
Pin new CLI installations to dsh 0.4.0-rc.2 (upstream `29eacede0b`).

## Why

The host already has the original messages, their attachments and the
delivery order. Even a next-step item can be waiting in an idle session.
Resuming the inbox preserves that work without rebuilding a prompt or
recording another input. The host can acknowledge an empty queue, so the
client waits for the [inbox projection](064-inbox-projection-queue.md)
to report claims. Marking a local removal would suppress that feedback.

## Consequence

Choosing a later entry while idle resumes the queue in order. The draft
and staged files stay available. A failed request leaves the mirror alone.
The [queue tests](../test/dsh-test-queue.el) cover both controls, a claim
before the reply, failure and a change of chat. See the [changelog](../CHANGELOG.md).

## Known limitations

Idle resumption requires [`session/resumeQueue`](../docs/rpc.md#idle-queue-resumption),
which returns HTTP 404 on the previous default, 0.3.0-rc.5 (`c23c446`).
The installer leaves existing CLIs in place. Emacs reports the version
requirement when no RPC reply arrives. Falling back to deletion would
reintroduce the same ordering and data loss risks. Editing remains text-only
and subagent queues remain read-only in Emacs.
