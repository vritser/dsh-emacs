# dsh-emacs — an Emacs client for DeepSeek Harness

[![CI](https://github.com/vritser/dsh-emacs/actions/workflows/ci.yml/badge.svg)](https://github.com/vritser/dsh-emacs/actions/workflows/ci.yml)
[![dsh](https://img.shields.io/badge/dsh-0.3.0--rc.4-blue)](https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.3.0-rc.4)

Use [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh`)
from Emacs: streaming replies, tool calls, workspace sessions, subagent chats,
Agent teamwork, file attachments, and model selection. Requires **Emacs 28.1+**,
with no mandatory third-party Emacs packages.

https://github.com/user-attachments/assets/9ee9fc66-1997-49b7-a921-5753690edafa

The development version (**0.9.0 - Unreleased**) targets **dsh 0.3.0-rc.4**.
Upgrade the server alongside the client. The model and effort pickers and
subagent controls use the [new RPC endpoints](docs/rpc.md#08-030-migration).
For a local server, use Node.js `^24.22.3 || >=26.13.1`. Emacs offers to
install the CLI if it is missing. If you already have dsh, follow the
[upgrade steps](#upgrading-dsh).

## Quick start

1. Clone the repository:

   ```sh
   git clone https://github.com/vritser/dsh-emacs.git ~/dsh-emacs
   ```

2. Add this to your Emacs configuration and evaluate it, or restart Emacs:

   ```emacs-lisp
   (add-to-list 'load-path (expand-file-name "~/dsh-emacs"))
   (require 'dsh-emacs)
   ```

3. Run `M-x dsh-emacs`. It opens the session list and starts a local server
   if needed, offering to install the dsh CLI when it is missing.
4. Configure a provider with `M-x dsh-emacs-add-provider`, or use
   `M-x dsh-emacs-open-web` for account sign-in and other provider families.
   Credentials and model settings stay on the dsh server.
5. Press `c` to create a session, use `C-c C-m` to choose a model, then type
   after `❯` and press `C-c C-c` to send.

For an existing server, configure [its address and authentication](#server-setup)
before connecting. A `use-package` example is in
[Customization](docs/customization.md#example-configuration).
For multiple project services, use the development version’s
[connection lifecycle and optional profile switcher](docs/server-switching.md).
After disconnecting, run `M-x dsh-emacs` to reconnect to the configured service.

For [math previews in replies and tables](docs/customization.md#math-previews), install
`mathjax` from GNU ELPA and set `dsh-emacs-markdown-latex` to `t`.
Previews require graphical Emacs 29.1+ with SVG support and Node.js.

## Using it

`M-x dsh-emacs` opens the session list. Press `p` on a top-level session to
pin or unpin it across Emacs and Web. Use `k` or `C-p` to move up.
By default, **Pinned** appears above **Recents** when populated. Pinned
sessions also lead their own workspace, most recently pinned first.
Set [`dsh-emacs-session-pin-display`](docs/customization.md#renaming-and-grouping)
to `both` (default), `group`, `workspace` or `nil` to choose where pins appear.

**Recents** shows the 15 most recently updated visible sessions outside
the Pinned group. All sessions keep their usual workspace rows.
Set `dsh-emacs-session-recents-limit` to change the count (zero hides Recents).
Set `dsh-emacs-session-recents-show-workspace` to nil to hide workspace labels
in both shortcut groups.
Press `RET` to open a session, `c` to create one, and `TAB` to fold a group
or expand available subagents.
From a local project, the command locates its existing workspace; from a chat,
it locates that session. `M-x dsh-emacs-open-session` picks from the cached
session list. New sessions open an editable draft during ordinary startup.
If the server has no default preset, press `C-c C-c` in the failed draft
to [choose a preset](docs/customization.md#choosing-a-session-preset) and retry.
During an explicit connect or service switch, wait for initialization to
finish before opening or creating a chat.
Opening an existing session in a fresh chat buffer completes only the latest
human round (a turn with a user-authored message), fetching extra pages for a
long round without moving your draft cursor. `C-c C-o` cancels an in-progress
history load; once finished, it loads 3 earlier user+assistant rounds by
default (`dsh-emacs-history-rounds`). This also retrieves earlier rounds
trimmed by `dsh-emacs-max-buffer-size`. Switching back to a live chat
preserves it.

Review [tool approvals](docs/customization.md#approval-prompts) in the chat.
Use `C-c y` to allow once or `C-c n` to reject. These keys target the card
at point, or the oldest actionable request in the chat when point is
elsewhere. The session list shows `[Approval]` beside chats with pending
requests. Reopen the chat on the same connection to answer a request you
already received. Completed decisions return as read-only history cards.
Click a heading or press `RET` on it to review the reason and command
when available.

In a chat, `M-x dsh-emacs-jobs-show-output` lets you choose a background
job from the current roster and view its output.

The PTC mode preset ID is now `ptc`. If your configuration sets
`dsh-emacs-default-preset` to `"code"`, change it to `"ptc"`.

Idle session dots, the `New Session` placeholder and muted text (timestamps,
reply footers, deliverable descriptions, subagent error notices) use the
theme's `shadow` face (grey by default). Running session dots are orange.
Blue means unread and red means an unread failure. Press `m` on a session
to [toggle its reading reminder](docs/customization.md#reading-reminders).

### Essential keys

| Key | Action in a chat buffer |
|---|---|
| `C-c C-c` | Send; while busy, queue input or interrupt if input and attachments are empty |
| `C-u C-c C-c` | Steer the running turn (default configuration) |
| `C-c C-b` | Interrupt the running turn |
| `C-c y` / `C-c n` | Allow a tool call once / reject it while a request is pending |
| `RET` on `继续生成` | [Continue a failed generation](docs/customization.md#continuing-a-failed-generation) and keep your draft and attachments |
| `C-c C-q` / `C-c C-j` | [Manage pending messages / background jobs](docs/customization.md#queue-and-job-menus) |
| `C-c C-m` / `C-c C-e` | Select a model / change reasoning effort, including in a [continuable subagent](docs/model-picker.md) |
| `C-c C-a` | Stage a file; repeat to add more |
| `C-c C-v` / `C-c C-d` | Paste a clipboard image / discard staged attachments |
| `C-c C-o` | Load 3 earlier user+assistant rounds; prefix chooses the count; press again to cancel |
| `C-c >` | Return to the draft and follow new output |
| `C-c C-w` / `C-c C-y` | Copy content / fork through the assistant reply at point |
| `C-c C-l` | Locate this session in the list ([jump preference](docs/customization.md#renaming-and-grouping)) |
| `C-c C-s` / `C-c M-s` (or `C-c M-l`) | [Switch sessions](docs/customization.md#switching-sessions) in this workspace / across all workspaces; the all-workspaces picker shows each row's workspace after its title |
| `C-c C-r` | Refresh the chat |
| `Up` / `Down` (`C-p` / `C-n`) | [Move to the start of the previous / next transcript line](docs/customization.md#moving-through-the-transcript); composer editing keeps stock motion |
| `M-p` / `M-n` | Recall previous / next input |
| `TAB` | Visit pending approval buttons from an empty composer or the transcript. In a draft, complete commands, skills, references, local paths, or words |

User messages stay left aligned with a teal left rail and light inner
spacing, with one blank line before and after each question. Answers
remain frameless; completion summaries leave a small gap above the answer without changing its font.
Ordinary Emacs undo applies only to the input, leaving the transcript intact.
Copying a user-message line yields its authored text; pasting does not carry
the conversation rail or spacing into the destination.
`M-x imenu` navigates the conversation's questions, newest first. Click a folded tool or
thinking header, or press `RET` on it, to expand it. A successful
`apply_patch` with recorded changes shows the file path or file count.
Expand it to review the changes by file and see the line totals.
When the Host recorded workspace changes for a turn, a collapsed **Changed
files · N files** row follows the reply; expand it for clickable paths and
line counts. Set `dsh-emacs-show-workspace-changes` to nil to hide it.
Once a turn ends,
continuous thinking and tool cards between replies fold into activity summaries
such as **Read files and ran commands**. Replies stay outside these groups.
Successful turns without mid-turn input also fold these activities under
**Completed…**. Every assistant reply stays visible, including progress
updates and answers followed by a tool call or a follow-up. **Failed** and **Stopped**
are non-foldable status rows, as are completion rows for turns with mid-turn input;
their internal activities still fold independently. Running turns stay open.
Earlier history extends disclosures without resetting manual expansion.
Set `dsh-emacs-fold-work-details` to `nil` and reopen the chat for a flat transcript.
See [Web folding rules and remaining differences](docs/web-folding.md).
Visible chat windows follow new output independently while their cursors and
views stay near the draft, preserving each editing position. Windows reading
older messages stay put; `C-c >` returns that window to the draft and following.
Typing from the read-only transcript jumps to the composer; extend
`dsh-emacs-composer-typing-commands` for a mode-specific editing command
(see [Customization](docs/customization.md#typing-from-the-transcript)).

The 0.7.0 release removes `dsh-emacs-group-consecutive-tools` and
`dsh-emacs-assistant-divider`; both are deleted, so remove any remaining
entries from personal configuration. Tool cards still fold independently and
assistant message spacing is unchanged. See
[Customization](docs/customization.md).

The unused Lisp helpers `dsh-emacs-modeline-set-cwd`,
`dsh-emacs-modeline-set-branch`, `dsh-emacs-modeline-teardown` and
`dsh-emacs-usage-p` are also removed in 0.7.0 without aliases. Remove calls
from personal Lisp code; cwd and branch follow the chat's `default-directory`
and cached Git detection. See [Mode-line](docs/modeline.md).

### References, commands, and attachments

- **`@` references** select server-side files, directories, sessions, or
  installed plugins. Discovery runs in the background; Corfu refreshes as
  results arrive, while other frontends may need another `TAB`. See
  [@ references](docs/reference.md).
- **`/` commands and skills** complete with `TAB`, including after a space
  inside a message. Use `/plan` for plan mode and `/plan off` to leave it.
  Submitted plans open in a review buffer. See
  [Slash commands](docs/slash-commands.md) and [Skills](docs/skills.md).
- **Attachments** are staged with `C-c C-a`, clipboard paste, or drag-and-drop.
  `C-c C-c` sends them with your input; a blank input uses their file names.
  See [Attachment staging](docs/customization.md#attachment-staging).
- **`!git status`** runs locally in the session's workspace. Its output is
  neither sent to the model nor saved in server history. Plain path completion
  also uses the machine running Emacs; use `@` for remote server files.
  See [Shell commands](docs/shell-commands.md).

Unfinished output stays in a compact transcript card, explicitly labelled
**Retry** (scheduled or started), **Cancelled reply**, or **Retry cancelled**
using the server's follow-up events. Recovery without an explicit retry event
shows **Retried** once another response arrives in the same turn and step.
Partial output remains expandable; hover the title for failure details. The
mode line keeps running activity and elapsed time without a separate retry
label. If outcome events are unavailable, the card says **Incomplete reply**.
Retry, cancellation, model errors and compaction failures share a status-dot
icon: orange for retry, red for failure, grey for cancelled/unknown. A failed
turn adds **This turn failed** with the reason below the title; its muted error
code rides on the **Failed** activity header.

### Goals, subagents, and questions

The composer shows the next pending message, then the active goal. `C-c C-g`
opens [goal actions](docs/customization.md#goal-actions); `C-c C-q` manages the
queue.
The default busy-send behavior is configurable with
`dsh-emacs-busy-enter-behavior`.

`M-,` returns to the originating position after opening files, sessions,
plans, images or job output. `M-x dsh-emacs-list-subagents` opens child
conversations. Continuable children accept follow-up input, while
one-shot children are read-only. See [Subagents](docs/subagents.md).

Enable Agent teamwork in a root chat with `M-x dsh-emacs-toggle-agent-team`.
The `Team` mode-line badge appears while the mode is on, and its tooltip counts
running, pending and completed shared tasks. See
[Agent teamwork](docs/agent-team.md).

Agent questions use your normal minibuffer completion. Pick an option or type
an answer; multiple-choice answers accept comma-separated options such as
`2,3`. Empty input skips a question. If a countdown appears, press `C-c C-t`
to remove the deadline without answering. Once a blocking question expires,
it closes. `C-c C-p` answers a tool question that the server kept pending.
See [Question prompts](docs/customization.md#ask-question-prompts).

If the server cannot activate the agent or reports an error outside a turn,
the open chat shows a **Session error** row above your draft.

### Appearance

The mode line shows model, usage, and activity. Install
[Motion Line](https://github.com/vritser/motion-line) separately for an animated
whale and elapsed clock; without it, activity captions remain static.
Native mode lines always keep the plain `DSH` major-mode label; the separate
whale-tail animation, caption and clock appear only during activity.
Doom keeps its static whale logo and existing layout.
Completed replies show Copy, Fork and tokens together on the left, in order.
Elapsed time appears in the compact Completed disclosure above the answer; add `duration` to
`dsh-emacs-reply-footer-items` to also show it in the footer.

Transcript event rows follow `dsh-emacs-render-style`: `full` (the
default) draws dsh-web's SVG icons where Emacs can, while `simple` leads every
event row with one compact dot (state-colored where the row carries state) and
mutes the rest of the row. In `simple`, the `继续生成` button is text only.

See [Theme settings](docs/customization.md#theme-settings),
[Mode line](docs/modeline.md), [Reply footer](docs/customization.md#reply-footer),
and [UI styling](docs/ui-styling.md) for configuration.

## Server setup

By default, dsh-emacs manages a local server. For a server you run yourself:

```emacs-lisp
(setq dsh-emacs-base-url "http://127.0.0.1:3080"
      dsh-emacs-server-auto-start nil)
```

Remote addresses, including HTTPS, never trigger a local server start.
Authentication is automatic for servers started by dsh-emacs. For an external
server, paste its printed launch URL (`http://host:port/?token=…`) into
`dsh-emacs-base-url`, set `dsh-emacs-server-auth-token`, or supply the token when
prompted. Successful prompted tokens are saved; a server restart may require
a new one. Reverse-proxy Basic auth is separate from the dsh launch token.

See [Server options](docs/customization.md#server-options) for configuration
and managed-process ownership,
[Adding providers](docs/customization.md#adding-providers) for model setup,
and [Editing dsh configuration](docs/customization.md#editing-dsh-configuration)
for local or TRAMP configuration files.

### Upgrading dsh

Run these commands on the machine that starts the server. If you use nvm,
run `nvm install 26` first, or `nvm use 26` if a compatible version is
already installed.

```sh
node --version
npm install -g @deepseek-ai/dsh@0.3.0-rc.4
dsh --version
```

Expect `0.3.0-rc.4`. Let active turns finish before restarting the server.
Restarting clears [reading reminders](docs/customization.md#reading-reminders)
for all clients connected to that server.

- **Emacs-managed server** — [check which CLI Emacs finds](docs/customization.md#checking-the-local-cli),
  then run `M-x dsh-emacs-server-restart`.
- **External server** — restart it where you launched it. Supply the new
  launch token if prompted.

## Documentation

- [Customization](docs/customization.md) — options, history, workspaces, approvals
- [@ references](docs/reference.md) · [Slash commands](docs/slash-commands.md) · [Skills](docs/skills.md)
- [Shell commands](docs/shell-commands.md) · [Model picker](docs/model-picker.md) · [Subagents](docs/subagents.md) · [Agent teamwork](docs/agent-team.md)
- [Mode line](docs/modeline.md) · [UI styling](docs/ui-styling.md)
- [Changelog](CHANGELOG.md) — release notes and breaking changes
- [Architecture](docs/architecture.md) · [RPC protocol](docs/rpc.md) · [0.3.0 adoption](docs/rpc.md#13-client-adoption-for-030)

## Contributing

Follow [AGENTS.md](AGENTS.md), keep changes focused, and run
`scripts/verify.sh` before pushing. It checks syntax, byte compilation, unit
tests, clean loading, and repository hygiene. CI runs the same gate on Emacs
28.1 and a current stable release. Optional
[GUI tests](docs/architecture.md#gui-display-regression-tests) and
[real-server tests](docs/architecture.md#real-server-e2e-testing) cover display
and transport behavior.

After editing source and finishing pending uploads/submissions,
`M-x dsh-emacs-reload` reloads it while preserving chats and drafts.
Upgrading live 0.8.0 connections requires disconnecting and reconnecting;
removed definitions and changed struct layouts require a restart.
See [Source reload](docs/customization.md#reloading-local-source).

## Acknowledgments

The UI mirrors [dsh web](https://github.com/deepseek-ai/deepseek-harness).
Markdown rendering and folding build on
[agent-shell](https://github.com/xenodium/agent-shell); mode-line stats and
compact token formatting follow [pi-mono](https://github.com/badlogic/pi-mono).

## License

[GPL-3.0-or-later](LICENSE) — GNU General Public License v3 or later.
