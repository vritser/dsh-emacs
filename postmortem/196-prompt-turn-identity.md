# 196 — Attribute echoes and turn completion to prompt requests

## Background

Commit `40c78e9` tracked outstanding prompt IDs. Commit `ab1b708` used
them to confirm queue previews. The transcript still matched text, so a
second identical send could confirm the first echo. If the first send
then failed, both copies remained. A separate problem at turn end cleared
every pending ID, including requests still waiting for a later turn.

## Decision

Keep each optimistic block's markers with its prompt ID. Confirm the
block using the ID echoed on the durable user message. Track the IDs
admitted by each turn independently of the transcript markers.

## Why

The queue projection and the session event stream arrive independently.
The session stream supplies both inbox claims and user messages. A claim
can precede a failure that prevents a user message from being recorded.
A replay can also contain the message but omit the original insertion.
Either source can identify the prompt. Equal text establishes no such
relationship, especially when two clients share a session.

## Consequence

One turn can complete without clearing the next prompt's progress or
notification. See the [input tests](../test/dsh-test-input.el), the
[history tests](../test/dsh-test-history.el) and the
[0.9.0 fixes](../CHANGELOG.md).

## Known limitations

If a turn ends before any input is reported, the client uses the sole
request pending when the turn started. With multiple candidates it
cannot determine ownership and leaves them pending. A message without
a prompt ID renders independently and cannot confirm a local echo.
