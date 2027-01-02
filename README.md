# dsh-emacs — an Emacs client for DeepSeek Harness

[![CI](https://github.com/vritser/dsh-emacs/actions/workflows/ci.yml/badge.svg)](https://github.com/vritser/dsh-emacs/actions/workflows/ci.yml)
[![dsh](https://img.shields.io/badge/dsh-0.4.0--rc.2-blue)](https://github.com/deepseek-ai/deepseek-harness/releases/tag/dsh-v0.4.0-rc.2)

Use [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh`)
from Emacs: streaming replies, tool approvals, workspace sessions, subagent
chats, Agent teamwork, file attachments, and model selection.

https://github.com/user-attachments/assets/9ee9fc66-1997-49b7-a921-5753690edafa

- **Requirements**: Emacs 28.1+ (no mandatory third-party Emacs packages).
- **Server version**: Targets **dsh 0.4.0-rc.2** (Node.js
  `^24.22.3 || >=26.13.1` for a local server). Emacs offers to install the CLI
  automatically; if you already have `dsh`, see [Upgrading dsh](#upgrading-dsh).

## Quick start

1. Clone the repository:

   ```sh
   git clone https://github.com/vritser/dsh-emacs.git ~/dsh-emacs
   ```

2. Load it in your Emacs configuration:

   ```emacs-lisp
   (add-to-list 'load-path (expand-file-name "~/dsh-emacs"))
   (require 'dsh-emacs)
   ```

3. Run `M-x dsh-emacs` to open the session list (starts a local server if
   needed, or offers to install the `dsh` CLI).
4. Configure a provider with `M-x dsh-emacs-add-provider`, or run
   `M-x dsh-emacs-open-web` for account sign-in. Credentials stay on the server.
5. Press `c` to create a session, `C-c C-m` to pick a model, type after `❯`,
   and press `C-c C-c` to send.

See [Server setup](#server-setup) for an existing or remote server,
[Server switching](docs/server-switching.md) for multiple services, and
[Customization](docs/customization.md#example-configuration) for `use-package`
and optional [LaTeX math previews](docs/customization.md#math-previews).

## Using it

### Session list

`M-x dsh-emacs` highlights the current chat or a project's unique matching
workspace. If several workspaces share a project root, press `C-c C-c` in
a new project draft to choose one. The `w` filter shows IDs for duplicate
workspace names. Multi-folder workspace headers show a directory count;
`I` describes all folders and `E` [edits them](docs/customization.md#workspace-folders),
including replacing a missing main folder (dsh 0.4).

- `RET` open session · `c` create session · `TAB` fold group or expand subagents
- `/` [search session history](docs/customization.md#searching-session-history)
  · `C-u /` choose archive scope. Open a match while results are still arriving.
- `p` pin/unpin across Emacs and Web (`k` / `C-p` moves up) · `m` toggle reading reminder
- Status dots show idle, running (orange), unread (blue), and unread failure (red).
  The main session stays orange while it or a direct subagent is running.
  `[Approval]` marks chats waiting on tool approval.

Pinned and Recents groups are configurable in
[Session and workspace controls](docs/customization.md#renaming-and-grouping).

### Essential chat keys

| Key | Action |
|---|---|
| `C-c C-c` | Send; while busy, queue input (or interrupt if empty) |
| `C-u C-c C-c` | Steer the running turn |
| `C-c C-b` | Interrupt the running turn |
| `C-c y` / `C-c n` | Allow a pending tool call once / reject it |
| `RET` on `↻ Continue` | [Continue a failed generation](docs/customization.md#continuing-a-failed-generation) |
| `C-c C-q` / `C-c C-j` | [Manage pending messages / background jobs](docs/customization.md#queue-and-job-menus) |
| `C-c C-m` / `C-c C-e` | Select model / reasoning effort ([model picker](docs/model-picker.md)) |
| `C-c C-a` / `C-c C-v` / `C-c C-d` | Stage file / paste clipboard image / discard attachments |
| `C-c C-o` | Load earlier rounds (prefix sets count; repeat to cancel) |
| `C-c >` | Jump to the draft and resume following output |
| `C-c C-w` / `C-c C-y` | Copy content / fork through the reply at point |
| `C-c C-s` / `C-c M-s` | [Switch sessions](docs/customization.md#switching-sessions) in this workspace / all workspaces |
| `C-c C-l` / `C-c C-r` | Locate session in the list / refresh chat |
| `C-p` / `C-n` (`Up` / `Down`) | Step through transcript lines; normal editing in composer |
| `M-p` / `M-n` | Recall previous / next input |
| `TAB` / `Shift-TAB` | [Visit visible chat buttons](docs/customization.md#chat-button-navigation) forward / backward. Press `RET` to activate the highlighted button |
| `C-g` while navigating buttons | Return to the position where you started |
| `TAB` in a nonempty draft | Complete `/`, `@`, paths, and words |

### Workflow highlights

- Select **View changes** for the [whole turn's diff](docs/customization.md#viewing-a-turn-diff)
  or expand **Edited N files** and select a text file for just its diff.
  In Emacs `diff-mode`, press `RET` on a hunk to visit the source or run
  `M-x dsh-emacs-add-context-dwim` to quote it in the original chat draft.
- **Quote context** with `M-x dsh-emacs-add-context-dwim`. It prefers the
  selection, then picks a paragraph, function, hunk, file diff or accessible
  buffer. In chat, quote a paragraph as a Markdown blockquote or run
  `dsh-emacs-add-context-reply` for the whole reply. Code and diffs keep
  their source labels. Use `M-,` to return.
  You can [bind each range separately](docs/customization.md#adding-editor-context).
- **Transcript & history**: Opening a chat loads the latest round; use `C-c C-o`
  for earlier history. Completed tool/thinking details and workspace file changes
  fold cleanly (`RET` or click to expand), `M-x imenu` jumps between questions,
  and typing in the transcript jumps to the composer. See
  [Reading history](docs/customization.md#reading-history) and
  [Folding rules](docs/web-folding.md).
- **`@` references, `/` commands & skills**: `TAB`-complete server-side files,
  sessions, and plugins with `@`, or slash commands (`/plan`, `/plan off`) and
  skills with `/`. Expand `Context recall` to read the text from referenced
  sessions. See [@ references](docs/reference.md),
  [Slash commands](docs/slash-commands.md), and [Skills](docs/skills.md).
- **Attachments & local shell**: Stage files (`C-c C-a`), paste clipboard images
  (`C-c C-v`), or drag-and-drop. Prefix commands with `!` (e.g. `!git status`)
  to run locally in the workspace without sending output to the model. See
  [Attachment staging](docs/customization.md#attachment-staging) and
  [Shell commands](docs/shell-commands.md).
- **Approvals & questions**: Review tool approvals inline (`C-c y` / `C-c n`)
  and answer agent questions via minibuffer completion (`2,3` for multi-select,
  `C-c C-t` to clear a deadline, `C-c C-p` for pending questions). See
  [Approval prompts](docs/customization.md#approval-prompts) and
  [Question prompts](docs/customization.md#ask-question-prompts).
- **Subagents, jobs & Agent teamwork**: Inspect child conversations with
  `M-x dsh-emacs-list-subagents`, view job output with
  `M-x dsh-emacs-jobs-show-output`, toggle teamwork with
  `M-x dsh-emacs-toggle-agent-team`, and press `M-,` to jump back. See
  [Subagents](docs/subagents.md) and [Agent teamwork](docs/agent-team.md).
- **Appearance & mode line**: Shows model, token usage, and activity (install
  [Motion Line](https://github.com/vritser/motion-line) for an animated whale
  and elapsed clock). Set `dsh-emacs-render-style` to `simple` for compact
  dot indicators instead of SVG icons. See [Mode line](docs/modeline.md),
  [Theme settings](docs/customization.md#theme-settings), and
  [UI styling](docs/ui-styling.md).

## Server setup

To connect directly to a running local or remote server, run
`C-u M-x dsh-emacs` and paste the full URL printed by `dsh web`, such as
`https://host.example/?token=…`. This skips local startup.

By default, `M-x dsh-emacs` manages a local server. To configure an existing
server as the default, use the following settings.

```emacs-lisp
(setq dsh-emacs-base-url "http://127.0.0.1:3080"
      dsh-emacs-server-auto-start nil)
```

Emacs-managed servers authenticate automatically. For external servers,
the authentication prompt accepts either the full HTTP or HTTPS launch URL
or just the token. If your login expires, press `g` in the session list.
The session list's login prompt can [switch servers](docs/server-switching.md)
after checking for unsent work. After a disconnect, `M-x dsh-emacs` retries
the configured server. Use `C-u M-x dsh-emacs` to choose another one.
You can also set `dsh-emacs-base-url` to the launch URL or set
`dsh-emacs-server-auth-token` to the token alone.

See [Server options](docs/customization.md#server-options),
[Adding providers](docs/customization.md#adding-providers), and
[Editing dsh configuration](docs/customization.md#editing-dsh-configuration).

### Upgrading dsh

Run these commands on the machine hosting the server (if using `nvm`, switch to
a compatible Node.js version first, e.g. `nvm use 26`):

```sh
node --version
npm install -g @deepseek-ai/dsh@0.4.0-rc.2
dsh --version
```

Expect `0.4.0-rc.2`. Let active turns finish before restarting:

- **Emacs-managed server**: run `M-x dsh-emacs-server-restart` (see
  [checking the local CLI](docs/customization.md#checking-the-local-cli)).
- **External server**: restart it where you launched it and enter the new
  launch token if prompted.

## Documentation

- [Customization](docs/customization.md) — options, history, workspaces, approvals
- [@ references](docs/reference.md) · [Slash commands](docs/slash-commands.md) · [Skills](docs/skills.md) · [Shell commands](docs/shell-commands.md)
- [Model picker](docs/model-picker.md) · [Subagents](docs/subagents.md) · [Agent teamwork](docs/agent-team.md) · [Server switching](docs/server-switching.md)
- [Mode line](docs/modeline.md) · [UI styling](docs/ui-styling.md) · [Web folding](docs/web-folding.md)
- [Changelog](CHANGELOG.md) — release notes and breaking changes
- [Architecture](docs/architecture.md) · [RPC protocol](docs/rpc.md) · [0.4.0 adoption](docs/rpc.md#14-client-adoption-for-040)

## Contributing

Follow [AGENTS.md](AGENTS.md), keep changes focused, and run
`scripts/verify.sh` before pushing (CI runs the same gate on Emacs 28.1 and
current stable). Optional
[GUI tests](docs/architecture.md#gui-display-regression-tests) and
[real-server tests](docs/architecture.md#real-server-e2e-testing) cover display
and transport behavior. The [offline benchmark](docs/streaming-performance.md#offline-performance-checks)
captures a source baseline and compares it with local edits in fresh Emacs
processes. Use `M-x dsh-emacs-reload` to reload local edits into a
running Emacs session ([details](docs/customization.md#reloading-local-source)).

## Acknowledgments

The UI mirrors [dsh web](https://github.com/deepseek-ai/deepseek-harness).
Markdown rendering and folding build on
[agent-shell](https://github.com/xenodium/agent-shell); mode-line stats and
compact token formatting follow [pi-mono](https://github.com/badlogic/pi-mono).

## License

[GPL-3.0-or-later](LICENSE) — GNU General Public License v3 or later.
