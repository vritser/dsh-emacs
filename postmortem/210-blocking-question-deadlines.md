# 210 — Observe blocking question deadlines on delivery

## Background

At `ada34d6`, [minibuffer deferral](208-question-input-deferral.md) kept
questions queued while another command owned the reader. Upstream
`22a53e17f6` (dsh 0.3.0-rc.4) also supports a Host deadline on blocking
questions. A Computer Use request can expire in that queue. Separately,
an agent activation failure can arrive outside a turn, with no turn
record to explain why a chat has stopped responding.

## Decision

Observe a blocking deadline at delivery once the chat socket is ready,
display the remaining time in the chat and reader, and require an explicit
`C-c C-t` to hold it. Show `api-session/error` as a live row in the owning
chat only outside a turn; a failed turn keeps its durable transcript row.

## Why

The [timed tool wait](073-timed-question-answers.md) can continue after
its foreground window closes. Observing a blocking deadline leaves its
timer running. Holding it permanently removes the time limit, a choice
that belongs to the user. Neither operation grants permission.
The countdown is an estimate. Only the Host knows whether a hold won a
race with expiry. A stream can end while the question remains answerable.

An agent error lacks a sequence and a retry target. Inserting it as live
information keeps it out of directory replay and turn continuation. The Host
also emits `api-session/error` for a failed turn, which already has a durable
row; the renderer ignores a live notice during an open turn and removes a
matching live row when the durable failure arrives.

## Consequence

The UI can indicate a pending deadline during another minibuffer command
without intercepting that command's input. The response still identifies
the waterfall delivery. See [the protocol](../docs/rpc.md#425-user-questions)
and [the changelog](../CHANGELOG.md).

## Known limitations

The client cannot show seconds before it receives a duration. While
disconnected, a lost observer retains the last estimate; a reconnect resumes
observation if the deadline is still active. Reopening history cannot recover
an expired blocking question or an out-of-turn error.
