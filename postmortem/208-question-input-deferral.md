# 208 — Defer ask prompts while the minibuffer is busy

## Background

At `d6458f6`, a question waterfall could open a minibuffer reader while
another command already owned the minibuffer, interrupting the user's
completion or prompt. Approval input used the same interaction slot at the
time; that surface has since moved into the transcript
([postmortem 209](209-inline-tool-approvals.md)). Question scheduling still
needed to stop stealing input.

## Decision

Questions keep a FIFO queue and the shared interaction slot. If another
command owns the minibuffer when a question arrives, install a temporary
`minibuffer-exit-hook` and schedule the drain after the outermost read
exits. The drain checks again in case another read has started. Retiring the
connection clears the queue and removes the hook. Plan documents and inline
approval cards remain independent of this slot; late answers continue to
reserve it while their picker and reader run.

## Why

A synchronous question reader would consume input meant for the command
the user is already running. Waiting for minibuffer exit preserves that
command and still lets the host withdraw queued work while the user
finishes. A one-shot hook drains promptly without polling or blocking the
WebSocket dispatcher.

## Consequence

A foreground question waits until the current minibuffer read returns,
then opens normally. Remote cancellation matches the active question;
approval cards no longer compete for the slot, and reload is no longer
blocked by a pending approval. The GUI regression test exercises an
unrelated `read-string` while a question arrives.

## Known limitations

A question remains queued for as long as the current minibuffer command
keeps reading; a command that never exits delays it indefinitely.
