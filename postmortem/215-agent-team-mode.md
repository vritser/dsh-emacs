# 215 — Add Agent teamwork mode and Team badge

## Background

The dsh 0.3.0-rc.4 host already runs Agent Teams: a root session opts in
through `agentTeams/setEnabled`, teammates share a durable task board through
host tools and dsh web, and the `agentTeam` projection exposes the saved
selection and non-deleted tasks. After `5593057`, dsh-emacs had generic
subagent navigation and recognized `team-message` wake sources, but it neither
decoded that projection nor sent the toggle RPC. Users could not enable the
mode or see its state and task counts from Emacs.

## Decision

Own the feature in a new `dsh-emacs-team.el`. `dsh-emacs-protocol.el` decodes
the projection and its tasks and encodes a JSON-boolean toggle request.
`dsh-emacs-events.el` applies the decoded cell from both follow snapshots and
live control projections to the owning chat. That chat keeps the latest
projection and a save guard.

`dsh-emacs-toggle-agent-team` sends the requested inversion only from the root
chat. It does not flip local state optimistically: the host projection is
authoritative and confirms the selection. Toggling is rejected locally in a
child chat, whether the child was opened through a subagent address or only has
a cached session row with origin `subagent`. While the save RPC is in flight,
another toggle reports that the change is still being saved.

The projection remains authoritative when saving fails. The host may append and
broadcast the selection before its persistence flush throws, so the badge may
already show the requested change when the RPC failure arrives. Emacs reports
the unconfirmed save as `Could not confirm Agent teamwork was saved: <error>`
in the echo area without forcing the badge back; a later projection updates the
badge silently, and the next toggle inverts the state the projection shows.
After a successful acknowledgement, the guard is released by the next host
projection, whether it reports the requested state or another state. If a live
projection arrived during the flight, the acknowledgement releases the guard
immediately rather than waiting only for the requested state. Emacs announces
the state the projection actually shows, staying silent when the projection was
cleared.

Snapshots and clears are ordered explicitly. A live `agentTeam` update or clear
that arrives while a follow snapshot is still rendering is preserved in a
per-chat snapshot slot, so the older snapshot value cannot overwrite it. A
live control `agentTeam: null` clears the local projection; a replacement
control baseline clears it on `null` or an absent key. A malformed non-null
value is ignored and keeps the last valid state. Follow snapshots keep their
existing absent/null-clears and malformed-ignored semantics.

`dsh-emacs-modeline.el` renders an enabled-only ` Team ` badge whose tooltip
reports running, pending and completed task counts; the badge is display-only
and explicitly hidden in child chats. `dsh-emacs.el` requires the module but
adds no keybinding or chat lifecycle hook. Agent teamwork exposes exactly one
`M-x` command.

A standalone read-only task-board buffer was considered and deliberately
dropped. It would have duplicated the host's task tools and dsh web's Shared
tasks panel without offering any mutation, reassignment or dependency-editing
path, while adding a second rendering surface and per-chat buffer lifecycle
(reuse, refresh, revert and close handling) to maintain. The badge tooltip
keeps the useful at-a-glance task state at a fraction of that surface.

## Why

The host projection is the single authority for mode state and task counts,
just as it is for Plan mode and subagents. An optimistic toggle could show a
mode that the host rejected or the server never supported. Because the host can
broadcast an appended selection before persistence fails, a failed save cannot
mean the shown state stays unchanged: the warning only says the save was not
confirmed, the badge stays on what the host actually projected, and the next
toggle inverts that shown state.

The guard is released by evidence rather than by waiting for a target match.
Any projection arriving after acknowledgement, or a live projection that
already arrived during flight, lets the next toggle proceed; waiting for the
requested state would wedge the toggle when another client changes the
selection or the projection never echoes the target.

Live updates and clears must survive a slow follow snapshot, or an older
snapshot could resurrect a stale badge after the user or another client already
changed the mode. Separating explicit clear from malformed non-null lets the
client drop known state on null or absence while retaining the last valid state
when a bad record arrives.

The task board is host-owned team state that agents mutate through their
tools; a read-only copy in Emacs would add little beyond the status counts.
Emacs keeps the toggle and a compact always-visible count summary, and leaves
ownership, blockers, write scopes, warnings and task edits to the host tools
and dsh web. Reusing ordinary subagent navigation avoids duplicating the
teammate roster in a second UI.

## Consequence

Users can toggle Agent teamwork from the root chat and see its enabled state
plus running, pending and completed task counts in the mode line. The ` Team `
badge is visible only while the root projection says the mode is enabled; a
child chat and an unknown projection stay hidden. Turning the mode off keeps
tasks and subagents on the host. When the host applies a selection before
persistence fails, the badge follows that projected state while the echo area
reports the unconfirmed save; later projections update the badge silently and
the next toggle uses the shown state. Protocol and projection routing,
snapshot-safe live updates, explicit clears, toggle guards and failure
reporting, child rejection, and badge behavior are covered in
[dsh-test-team.el](../test/dsh-test-team.el). Agent teamwork adds exactly one
user-facing command, `M-x dsh-emacs-toggle-agent-team`, and no keybinding and
no task-board buffer. [docs/agent-team.md](../docs/agent-team.md) records the
workflow.

## Known limitations

There is no task-board UI in Emacs: ownership, blockers, advisory write scopes,
scope warnings, projection failures and the task list itself are not shown,
and tasks cannot be created, claimed, completed, reassigned or reordered from
Emacs. The badge tooltip reports running, pending and completed counts only;
use the host's task tools or dsh web to inspect and manage shared tasks. Child
chats do not carry a separate badge or task view. State is live only: reopening
a chat waits for the follow snapshot, which requires a host that publishes
`agentTeam`. Adding projection fields changes the internal follow-projection
struct layout, so an already-running Emacs needs a restart for a clean load.
Deliberately deferred: a model-picker settings pane and a disable confirmation
after the first model request.
