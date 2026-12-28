# 239 — Quote editor context in a chat draft

_Reply formatting superseded by [241](241-reply-blockquotes.md)._

## Background

File references and attachments cannot capture an unsaved edit, a few
lines of compiler output or part of an assistant reply. The chat already
had [reply boundaries](043-copy-dwim.md) for copying (`0a1ec20`) and
accepted input while a session was starting (`63293e8`).

## Decision

`dsh-emacs-add-context-dwim` quotes the active region first. Otherwise
it uses the current paragraph in prose or an assistant reply, the defun
in code, or the hunk or file in Diff mode. Seven commands let users bind
a specific range. All eight commands share capture, destination selection
and insertion.

## Why

A dedicated binding must keep its meaning when the mark is active. For
example, the hunk command always quotes a hunk. If the range is missing,
the command stops before leaving the source. Restricting paragraph motion
to one reply prevents a quote from spilling into neighboring messages.

Fenced text survives draft activation. Stripping read-only properties
from the excerpt and its label keeps both editable in the draft.
Appending preserves existing references and staged attachments. A leading
`!` blocks insertion because subsequent lines could run as shell commands.

## Consequence

The input module owns capture and insertion (`ec4868b`). The entry point
routes replies and [turn diffs](240-native-turn-diff.md) to their own
chat. For other sources it matches open chats and drafts by connection
and project root, keeping nested projects separate. Users can collect
excerpts with `M-,` between visits and decide when to send the draft.

## Known limitations

Quotes capture the rendered text at invocation time. A streaming reply
can still grow. Local project lookup creates a draft if no open target
matches. Remote sources require an explicit choice of an open target.
