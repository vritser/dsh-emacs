# 222 — Give session data and shared operations a single owner

## Background

The session index in `a485893` was coordinated by the same file that
assembled all its callers. Workspace moves and live updates maintained
separate reorder algorithms. The catalogs had separate implementations
of request identity and empty-result handling (`28c81b5`, `a596f8b`).
Plan needed a function from the renderer to send a desktop notice.

## Decision

Keep session and workspace data in a UI-independent directory module.
The server module checks which session a command can target. The list
module owns session actions and workspace RPCs. Creation, activation and
opening a notification destination stay in the coordinator.

Give command and skill reads one cache keyed by catalog kind and session.
Move desktop delivery to a module that Plan and interaction load directly.
Keep vertical movement with the input boundary and transcript copying with
history navigation.

## Why

The directory can serve a label or reorder workspaces without loading
chat commands. The request cell identifies the only read allowed to
publish. Checking for an entry again when a timer fires avoids repeating
a completed read even when the result is empty. The two catalogs retain
their distinct rules for a pending synchronous read. A standalone Plan
can post a notice without a reverse dependency on rendering.

## Consequence

The same code handles directory order from the RPC and event stream.
Copying the latest reply walks back only to the first nonempty body.
Line movement and the post-command hook share a clamp, preserving the
behavior introduced in `430681d`. Public catalog commands and their
customization options stay in the command and skill modules.

## Known limitations

Opening a chat still needs the assembled application. Public session and
workspace autoloads load the entry point for this reason. Desktop actions
still validate the connection and Emacs instance as in `0cfdd93`.
