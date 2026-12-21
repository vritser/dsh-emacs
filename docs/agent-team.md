# Agent Team Mode

Agent teamwork lets a root session and its [subagents](subagents.md) coordinate
through the host's durable shared task board. dsh-emacs exposes the mode's
selection and a live status badge; teammates still use the host's normal
subagent, messaging and task tools, and the shared tasks themselves are viewed
and managed through those host tools or dsh web. Team mode is a setting of the
root session: descendants inherit its live selection.

## Enable and disable

Run `M-x dsh-emacs-toggle-agent-team` in the root chat. It calls the host's
`agentTeams/setEnabled` RPC with the saved selection inverted. The `agentTeam`
projection is authoritative: the badge does not change optimistically, and the
host may publish the new selection before the RPC reports its result. While the
RPC is in flight, another toggle reports that the change is still being saved.

If the host cannot confirm the save, Emacs reports
`Could not confirm Agent teamwork was saved: <error>` in the echo area. The
projection still governs the badge, so the badge may already show the requested
change when the host applied the selection before persistence failed. A later
projection updates the badge silently, and the next toggle inverts the state the
projection shows.

After a successful acknowledgement, the save guard is released by the next host
projection, whether it reports the requested state or another state. If a live
projection already arrived during the flight (whether it matches the requested
state or differs from it), the acknowledgement releases the guard immediately
instead of waiting for a target match. Emacs announces the state the projection
actually shows (staying silent when the projection was cleared).

Only the root conversation can change the mode; a child chat reports that the
change belongs to the root session. A chat counts as a child both when it was
opened through a subagent address and when it only has a cached session row
with origin `subagent`.

Agent teamwork has no slash command. Turning it off hides Team tools and
guidance from subsequent model steps while retaining shared tasks, teammates
and subagent conversations. Enable it again to resume coordinating. Follow
[dsh's Agent Teams documentation](https://github.com/deepseek-ai/deepseek-harness)
for the host-side tool behavior and deployment limits.

## Task visibility

dsh-emacs does not open a separate task-board buffer. The host's `agentTeam`
projection still carries the shared tasks, and the ` Team ` badge's tooltip
reports how many of them are running, pending and completed. Ownership,
blockers, write scopes, advisory scope warnings and projection failures are not
rendered in Emacs: inspect or change tasks with the host's task tools or dsh
web's Shared tasks panel. Turning the mode off keeps the host's tasks and
subagents; the badge is hidden while the mode is off and is explicitly hidden
in child chats.

## Mode line

While Agent teamwork is enabled, the root chat shows a ` Team ` badge beside
the Plan indicator and activity segment. Its tooltip reports running, pending
and completed shared task counts. The badge is display-only: it has no click
action or associated command. It is hidden when the mode is off, the projection
is unavailable, or the chat is a child; child chats explicitly suppress the
badge rather than relying on the host to report the mode as disabled.
`M-x dsh-emacs-toggle-agent-team` reports failures and the saving guard in the
echo area. See [Mode line](modeline.md#agent-teamwork) for the badge details.

## Projection updates and clears

The `agentTeam` cell is live state. A live projection update, including an
explicit clear, that arrives while a follow snapshot is still rendering is
preserved; the older snapshot value cannot overwrite it.

A live control `agentTeam: null` clears the local projection. A replacement
control baseline also clears it when `agentTeam` is `null` or absent. A
malformed non-null value is ignored and keeps the last valid projection. Follow
snapshots keep their existing rule: absent or explicit null clears, and a
malformed non-null value is ignored.

## Protocol and module ownership

`dsh-emacs-protocol.el` decodes the `agentTeam` projection into
`dsh-protocol-team-projection` and its tasks into `dsh-protocol-team-task`, and
encodes `agentTeams/setEnabled` with a real JSON boolean. `dsh-emacs-events.el`
routes the projection from follow snapshots and live `session/control` updates,
holding a live update or clear that arrives during a follow snapshot so the
snapshot cannot overwrite it. `dsh-emacs-team.el` owns the per-chat projection
mirror, the save guard and the toggle command. `dsh-emacs-modeline.el` owns the
enabled-only badge and its task counts. `dsh-emacs.el` requires
`dsh-emacs-team`; it adds no Agent Team keybinding and no chat lifecycle hooks.
Agent teamwork adds exactly one `M-x` command: `dsh-emacs-toggle-agent-team`.

## Known limitations

- There is no task-board UI in Emacs: task ownership, blockers, write scopes,
  scope warnings, projection failures and task history are not shown, and
  tasks cannot be created, claimed, completed or reassigned from Emacs, nor
  can dependencies be edited. Use the host's tools or dsh web; the badge
  tooltip reports running, pending and completed counts only.
- The badge follows the root session's `agentTeam` projection and is explicitly
  hidden in child chats, which also reject toggles locally; a child does not
  carry a separate status badge or task view.
- State is live rather than stored offline. Reopening a chat waits for its
  follow snapshot to supply the projection before the badge appears; a live
  update that arrives first is preserved over that snapshot.
