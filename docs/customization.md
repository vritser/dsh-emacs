# Customization Options

## Example configuration

If you already use `use-package`, this is an alternative to the README's
minimal loading configuration. Adjust `:load-path` to your checkout:

```emacs-lisp
(use-package dsh-emacs
  :load-path "~/dsh-emacs"
  :commands (dsh-emacs dsh-emacs-new-session)
  :custom
  (dsh-emacs-base-url "http://127.0.0.1:3080") ; server address
  (dsh-emacs-default-preset "ptc")            ; preset for new sessions
  (dsh-emacs-server-start-on-init t)          ; start the server eagerly
  :bind (("C-x d" . dsh-emacs)
         :map dsh-emacs-mode-map
         ("C-c C-a" . dsh-emacs-attach-file)))
```

Provider credentials and model configuration belong to dsh; open its web UI
with `M-x dsh-emacs-open-web`. Select the current session's model with
`C-c C-m`, or change only its reasoning effort with `C-c C-e`.
`dsh-emacs-default-model` supplies a display fallback and does not choose the
model used by a session.

Composer rows use the buffer background. The former
`dsh-emacs-input-box-face`, `dsh-emacs-color-input-bg` and
`dsh-emacs-color-input-bg-dark` settings are removed in 0.6.0; remove these
entries from personal theme configuration. Goal icon, label, body and action
faces remain separately customizable.

The 0.7.0 release removes `dsh-emacs-group-consecutive-tools` and
`dsh-emacs-assistant-divider`; both are deleted, so remove any remaining
entries from personal configuration. Neither option affected the transcript.
Tool cards fold independently, and assistant
bodies keep their existing spacing. Tool visibility and initial expansion
remain controlled by `dsh-emacs-show-tool-calls` and
`dsh-emacs-tool-expand-by-default`. See
[decision 122](../postmortem/122-remove-inactive-transcript-options.md).

## Theme settings

Use `M-x customize-group RET dsh-emacs-faces RET` to edit shared faces.
For message text, customize `dsh-emacs-user-block-face` and
`dsh-emacs-assistant-body-face`. The graphical rail beside each user
message uses `dsh-emacs-user-border-face`.

When upgrading to 0.9.0, remove `dsh-emacs-color-user`,
`dsh-emacs-color-assistant`, `dsh-emacs-color-border`,
`dsh-emacs-color-border-muted` and their `-dark` variants from your settings.
These colors applied only to unused faces. See [UI styling](ui-styling.md)
for the faces used by the transcript, tool cards and session list.

## Task folding

`dsh-emacs-fold-work-details` defaults to `t`. Once a task completes
successfully without mid-turn input, one **Completed in 4m 10s** row
controls the work before, between and after assistant replies. Every reply
stays visible, even when a tool call or a short follow-up comes after the
main answer. The duration uses server turn timestamps. Without both
timestamps the label is **Completed**. The question, deliverables and reply
actions remain visible. Click the row or press `RET` on it to toggle the
work without changing the individual tool-card folds.

This applies to live completion and loaded history, independently of
`dsh-emacs-reply-footer-items`. Reconnects and older-page loads preserve manual
expansion. Completed tasks also fold a partially loaded tail: the loaded work
bounds the disclosure, and older pages extend it without resetting your choice.
When the Host records workspace changes, a collapsed **Edited N files** row
appears in the turn tail. It follows the same event order as Deliverables.
Expand it for individual file diffs or select [View changes](#viewing-a-turn-diff)
for the whole turn. Set `dsh-emacs-show-workspace-changes` to nil
to skip fetching and displaying the row.

Failed and stopped turns show non-foldable **Failed** / **Stopped** status
rows without elapsed time. Mid-turn input also prevents whole-turn folding.
In these cases all replies remain visible, while contiguous thinking/tool cards
between replies still fold into separate activity summaries. Even one card can
form a group. Summaries count distinct calls by category, not files or steps;
thinking-only groups say **Analysis completed**.
Successful turns can fold their process even without a final answer. A turn
with no process content has only a non-foldable completion row. Active and
unknown-ending tasks do not receive a whole-turn disclosure.
Search reveals its matching activity; expand/collapse-all includes both layers.
This follows ordinary Web's default **detailed + completion** policy: running
activities stay flat, and grouping begins when the turn ends. There is no
mode matrix or next-input timing setting in Emacs. See
[the audited Web rules and remaining differences](web-folding.md).

To retain the flat transcript, set the option to `nil`, preserve any draft,
then close the chat buffer and reopen the same session from the session list.
`C-c C-r` reconnects without rebuilding existing transcript text or folds:

```elisp
(setq dsh-emacs-fold-work-details nil)
```

## Reloading local source

Run `M-x dsh-emacs-reload` after saving package source edits. It preserves
current option values, drafts, attachments and connections while refreshing
face defaults, package keymaps and presentation. Custom face overrides remain
in effect; ad-hoc modifications to package keymaps are replaced by their
source defaults and must be reapplied after reload. There is no default
keybinding and no server restart or prompt submission.

An older running Emacs first needs `M-x load-file` on the checkout's
[dsh-emacs-reload.el](../dsh-emacs-reload.el). Wait for active readers, session
creation, history loading, uploads and prompt/command submission responses to
finish before invoking the command. A submission is no longer pending after
its response is handled; ordinary model streaming does not block reload. It does
not recreate existing transcript text or in-flight lexical callbacks; removed
definitions, changed struct layouts and changed major-mode initialization
require a restart. See [Source reload](architecture.md#source-reload) for
source-directory selection, preflight checks and partial-failure behavior.

Live sockets opened by 0.8.0 have no captured endpoint ownership. Upgrading
those sockets through reload requires an explicit reconnect: finish or save
unsent work, then after loading the new sources run `dsh-emacs-disconnect`,
reload again, and reconnect with `dsh-emacs-connect` or `dsh-emacs-switch`.
Reload reports this requirement instead of claiming the old connections were
preserved. Restarting Emacs also avoids this migration step. Routine reloads
of sockets created by 0.9.0 retain their recorded ownership.

## Common options

The most commonly used options, straight in your config:

```elisp
(setq dsh-emacs-base-url "http://127.0.0.1:3080")  ; dsh service URL; a `?token=...` query (the URL dsh prints) is read for auth and stripped before paths are appended
(setq dsh-emacs-server-auth-token nil)             ; token alone for an external server. Managed servers supply it automatically.
(setq dsh-emacs-history-window 30)                  ; maximum messages per opening or older-history network batch
(setq dsh-emacs-history-rounds 3)                  ; complete earlier user+assistant rounds per C-c C-o; opening always completes only one
(setq dsh-emacs-show-thinking t)                   ; show thinking content in the Think rows (on by default; nil = hide, unlike dsh web)
(setq dsh-emacs-thinking-style 'expand)            ; live thinking: expand = stream the body then fold (default); inline = dsh web's compact collapsed row with a running paragraph preview
(setq dsh-emacs-show-tool-calls t)                 ; show tool calls
(setq dsh-emacs-show-workspace-changes t)          ; show the Edited N files row after a turn (nil = hide)
(setq dsh-emacs-stream-markdown-limit 8192)        ; pending characters before idle formatting; nil = synchronous
(setq dsh-emacs-default-cwd default-directory)     ; fallback working directory for new sessions (interactive ones use the current buffer's default-directory first)
(setq dsh-emacs-new-session-auto-project t)        ; auto-detect the Emacs project of the working directory and place new sessions in its workspace (nil = always start in CWD)
(setq dsh-emacs-default-model "claude-opus-4-5")   ; default model name
(setq dsh-emacs-default-preset "standard")         ; default agent preset for new sessions (nil = host default; "standard"/"minimal"/"ptc"/"cordis" or a user preset id)
(setq dsh-emacs-model-group-format #(" %s " 0 4 (face vertico-group-title))) ; provider group-header format inside the model picker (nil = hide group titles)
(setq dsh-emacs-input-history-length 50)           ; prompts kept for M-p / M-n recall
(setq dsh-emacs-input-history-cross-session nil)   ; M-p / M-n recall only the current session's prompts (nil, default); t = recall prompts from every session
(setq dsh-emacs-composer-typing-commands (append dsh-emacs-composer-typing-commands '(my-insert-command))) ; extra commands that jump to the composer when invoked from the transcript
(setq dsh-emacs-word-completion-limit 100000)      ; how many characters above the input TAB searches when completing an ordinary word from the draft/transcript (nil = whole buffer)
(setq dsh-emacs-busy-enter-behavior 'queue)          ; what C-c C-c does while a turn runs: `queue` lines input up as the next turn (default), `steer` wakes the running agent before its next step, `stop` interrupts like before; `C-u C-c C-c` explicitly sends a nonempty message with steer mode regardless of this setting or the local busy indicator, a blank input with no staged attachments interrupts a running turn, and `C-c C-b` interrupts explicitly (C-c C-q manages the queue)
(setq dsh-emacs-question-skip-key "C-c C-s") ; key that skips the current ask question inside the reader (nil = no shortcut; empty input also skips)
(setq dsh-emacs-ui-label-separator "·")            ; separator between Think/Tool title and its right-side summary ("" = plain gap)
(setq dsh-emacs-render-style 'full)             ; transcript event icons: full = dsh-web SVG icons (text/dot fallback without a graphical display or SVG), simple = one state-colored dot and muted row text
(setq dsh-emacs-tool-titles '(("pwsh" . "PowerShell"))) ; tool name -> display title overrides (icons follow `dsh-emacs-render-style`; unnamed tools get a humanized name, e.g. grep -> "Grep")
(setq dsh-emacs-attach-media-types '("image/png" "image/jpeg" "image/webp" "image/gif")) ; image types sent inline (`C-c C-a' file attach, `C-c C-v' clipboard paste, `M-x yank-media'); every other file is uploaded at submit time
(setq dsh-emacs-attach-max-file-size (* 32 1024 1024)) ; largest staged file, in bytes; checked again at upload (nil = no limit; inline images are not governed by it)
(setq dsh-emacs-render-image-thumbnail-lines 4)     ; height of one transcript image thumbnail, in text lines (dsh web uses 64px tiles); a lone image uses the same gallery style
(setq dsh-emacs-session-auto-refresh-interval nil) ; seconds between automatic session-list refreshes (nil = off)
(setq dsh-emacs-session-jump-target 'recents)      ; recents (default) or workspace: chat-to-list jump destination
(setq dsh-emacs-session-pin-display 'both)         ; both, group, workspace or nil
(setq dsh-emacs-session-recents-limit 15)          ; recently updated sessions (0 = hide Recents)
(setq dsh-emacs-session-recents-show-workspace t)  ; prefix Pinned and Recents titles with [workspace]
(setq dsh-emacs-workspaces-collapsed-by-default nil) ; workspace and Ungrouped groups start expanded (t = collapsed); TAB/RET overrides a group in the current list buffer
(setq dsh-emacs-composer-goal-actions t)             ; show pause/resume/edit/clear buttons on the Goal Row (nil = hide them; M-x dsh-emacs-goal-* commands still work; dsh-emacs-goal-actions-toggle toggles the current buffer)
(setq dsh-emacs-reference-auto-complete t)          ; typing "@" in the input pops the file/session/plugin reference menu (TAB and M-x dsh-emacs-reference always work; see docs/reference.md)
(setq dsh-emacs-reference-prefetch t)               ; first-open async pre-fetch of bare "@" candidates for every frontend, including Corfu
(setq dsh-emacs-reference-prefetch-delay 0.5)       ; idle gap before the @ pre-fetch runs
(setq dsh-emacs-reference-fetch-delay 0.15)         ; idle debounce before a typed @ token re-fetches its candidates
(setq dsh-emacs-reference-max-files nil)            ; file/directory candidates shown in the "@" popup (nil = all host results)
(setq dsh-emacs-reference-max-sessions nil)         ; session candidates shown in the "@" popup (nil = all host results)
(setq dsh-emacs-reference-max-plugins nil)          ; installed-plugin candidates shown in the "@" popup (nil = all matching plugins)
(setq dsh-emacs-skill-prefetch t)                   ; first-open pre-fetch of the `skills.list' catalog that shares the "/" menu with slash commands (see docs/skills.md)
(setq dsh-emacs-skill-prefetch-delay 0.5)           ; delay before the skill pre-fetch runs
(setq dsh-emacs-modeline-enabled t)                  ; whether the mode-line stats are enabled
(setq dsh-emacs-modeline-show-step nil)              ; show the running turn's step badge next to the spinner (nil = hide it)
(setq dsh-emacs-shell-require-confirm nil)          ; ask y-or-n-p before running a `!` line (nil = run immediately, like M-!)
(setq dsh-emacs-shell-max-output 50000)             ; cap on a `!` command's captured output shown in the transcript
(setq dsh-emacs-shell-null-stdin t)                 ; close `!` commands' input pipe immediately (EOF, independent of shell syntax)
(setq dsh-emacs-shell-timeout nil)                  ; nil = no limit; positive integer seconds only (surviving background children are untracked)
(setq dsh-emacs-jobs-kill-arm-seconds 3)           ; how long the stop confirmation after C-c k waits for a confirming k
```

## Render style

`dsh-emacs-render-style` chooses what leads each transcript event row.
`full` (the default) draws dsh-web's own SVG icons: per-tool variant icons,
the Think sparkle, todo checklist, goal dartboard, turn-trigger paper plane
and context recall outline. On non-graphical frames and in Emacs builds
without SVG support there is no emoji fallback: ordinary tool rows use one
dot in the tool accent, while goal tools and the Think, todo, turn-trigger and
context recall rows keep their `◎`, `✶`, `▤`, `➤` and `⤓` text
glyphs.

- `simple` leads every event row with one dot and mutes the rest of the row:
  titles and summaries use `dsh-emacs-event-row-face` (readable grey; labels
  add bold) and status text uses the muted metadata face, so color is reserved
  for the leading dot. Tool dots follow state (purple
  `dsh-emacs-tool-icon-face` pending, green `dsh-emacs-tool-success-face`
  success, red `dsh-emacs-tool-error-face` error,
  `dsh-emacs-tool-stopped-face` stopped); the live Think dot uses
  `dsh-emacs-thinking-face` and the completed fragment's dot joins the muted
  row (its title text is muted too); todo `dsh-emacs-tool-icon-face`, goal
  `dsh-emacs-composer-goal-face`, and turn-trigger and context recall
  `dsh-emacs-meta-face`.
- The option restyles newly rendered rows only; reopen a session or wait for
  new rows to update an existing transcript. The `⏸ interrupted` body line and
  execution-status dots are unchanged; `simple` renders the interrupted tool
  leading mark as a stopped-face dot instead of `◐`. Expanded card bodies keep
  their own content colors (for example an error footer or a todo checkbox).

## Chat button navigation

Press `TAB` in an empty composer to visit buttons in the current window.
Press `Shift-TAB` to go backward and `RET` to activate the highlighted
button. Moving between buttons never submits a request.

While a button is highlighted, `C-g` returns to where you started, even
in the middle of a draft. This also works immediately after copying a
reply. Moving the cursor normally ends button navigation and restores
the usual `C-g` binding.

- While approval buttons are visible, the cycle includes only those
  decisions and the composer.
- Otherwise, **↻ Continue** comes first when available. Other buttons follow
  in reading order, including **View changes**, **Copy** and **Fork**.
  Folded content and disclosure titles are skipped.
- After the last button, `TAB` returns to the end of the draft if it is
  visible. When reading older messages, navigation wraps within the window.
  Use `C-c >` to jump back to the draft from anywhere.

In a nonempty draft, `TAB` keeps completing text. Use `Shift-TAB` to reach
the last visible button without clearing the draft.

## Reading history

| Key | Command | Behavior |
|---|---|---|
| `C-c C-o` | `dsh-emacs-load-older-history` | Load 3 complete earlier user+assistant rounds; invoke again while loading to cancel |
| `C-u 1 C-c C-o` | Same, with prefix | Load one complete earlier round |
| `C-u 5 C-c C-o` | Same, with prefix | Load five complete earlier rounds |
| `C-c >` | `dsh-emacs-goto-latest` | End of draft, following new output in this window |

`M-x imenu` (`imenu`) chooses from the loaded questions, newest first, using
your normal Imenu frontend; the chat buffer installs its user-message index and
rescans it automatically.

`dsh-emacs-history-rounds` defaults to 3 and controls manual `C-c C-o` loads.
Opening a fresh chat completes only the latest human round, independently of
this option: the initial snapshot appears first, then additional pages fetch
that round's start if needed without moving your draft cursor. A snapshot that
starts at a host-woken turn also backs up to the preceding human round. No
extra pages are requested when the snapshot already contains a human round.
Switching to an already-open chat reuses its existing transcript. Reconnects do
not restart a canceled load. The active human round counts too: completeness
means including its user message and all available following turns, not
waiting for the assistant to finish.

A **human round** is a turn containing a user-authored message. Child messages,
settled subagents and goal continuations wake turns without a user prompt; they
belong to the human round that preceded them. Child- and goal-woken turns
therefore load with that earlier human round, and a loaded page starts at the
oldest kept human round's turn. The numbers in `Loaded rounds X–Y` are turn
numbers, so a run of host-woken turns inside the range is not counted in the
round total.

`dsh-emacs-history-window` limits messages per network batch, including the
opening snapshot. Long rounds may take multiple requests: the smaller the
batch, the more requests, though the count is bounded by the session length.
Even one very long round can require substantial staging memory and synchronous
rendering; the per-request cap is not a total opening-work budget.
`C-c C-o` cancels a pending load, including automatic opening completion.
Progress reports how many additional rounds are ready; staged pages and the
pagination cursor are published only after that range is fetched. Failed or
canceled fetches leave the initial tail and live output intact, so a later
`C-c C-o` can retry without skipping a staged partial round. If fewer rounds
remain, all remaining history is loaded and the completion message reports
the actual count and “beginning of history”.

Round numbers appear only in the completion message, for example
“Loaded rounds 7–9 (3 rounds)”; no labels are added to the transcript. For a
manual `C-c C-o` load, the initiating window visits its start. The old position
is saved in the mark ring
(`C-u C-SPC` returns there). If you move point or switch windows while waiting,
the loader preserves your current view. Other windows always retain their
reading positions. Navigation leaves the draft untouched; `M-p` / `M-n`
continue to recall input text. Imenu and `C-s` / `C-r` cover loaded text only.
Imenu rebuilds its directory automatically while the buffer stays under its own
`imenu-auto-rescan-maxout` (600 kB by default), so a session allowed to grow
past that — for example with `dsh-emacs-max-buffer-size` nil — needs the
directory's `Rescan` entry to pick up newly loaded questions.

Each window follows output only while its point is in the input and its view
is near that draft point (the bottom test allows roughly one window height
plus ten rows of slack, so a small scroll keeps following). This applies to
multiple views of one chat and to different chat buffers: each keeps its own
draft cursor, even in an unselected window or a long multiline draft with the
prompt above the viewport. Move point into earlier text, or scroll past that
slack, to read independently of other windows.

The default `dsh-emacs-max-buffer-size` is 200000 characters. The renderer
checks this soft limit after snapshots and completed live turns. It defers
trimming while an approval is pending, while loading older history,
while a window is not following (its point
is above the input, or its view is scrolled beyond the slack), and when the
input area's position cannot be located — so a cut never lands inside the
draft. In chats with server pagination, a cut keeps the opening user
message of the retained round. The latest round can exceed the limit.
Use `C-c C-o` to fetch trimmed rounds again. Trimming can resume at the
next check. Set
this option to nil to retain all loaded text; long sessions can then use more
memory.

## Viewing a turn diff

Click **View changes** or press `RET` on it to see the whole turn, even
while the row is collapsed. To see just one file's diff, expand **Edited N files**
and click its path or press `RET` on it. Paths marked `binary` or `oversized`
open the file directly because they have no text hunks.

Recorded changes open in a read-only Emacs `diff-mode` buffer with your
usual Diff bindings. Selecting the same diff again reuses its buffer.
When the only entry is a text file, both links share a buffer.
Turn diffs set `diff-refine` to `nil` locally for line-level highlighting.
Use `M-x diff-refine-hunk` to highlight changes within lines for one hunk.
Other Diff buffers keep your settings.

| Default key | Action |
|---|---|
| `n` / `p` | Next or previous hunk |
| `N` / `P` | Next or previous file |
| `RET` | Visit the source for the current hunk with `diff-goto-source` |
| `g` | Reload the same file or whole turn from the Host |
| `q` | Quit the diff window |

To quote a change, run [`M-x dsh-emacs-add-context-dwim`](#adding-editor-context).
It appends the selection to the originating chat's draft. With no selection
it quotes the current hunk, or the whole file diff from a file header.
Use `M-,` after quoting to return to the diff. Send the draft with
`C-c C-c` when ready.

Relative paths use the turn's working directory. Local files may have
changed since the turn ended.

## Adding editor context

Run `M-x dsh-emacs-add-context-dwim` at the source. The active region
always wins. Without a selection, DWIM uses the paragraph in text modes
(including Markdown and Org) and assistant replies, the hunk or file at
point in Diff mode, or the current defun in programming modes. It uses the
accessible buffer in other modes and when there is no defun. In a chat,
put point inside the reply or make a selection. DWIM never falls back to
quoting the whole conversation.

Each range also has its own command. These commands ignore an active
selection unless you ask for the region. If the requested range is
missing, the command stops before selecting a chat.

| Command | What it quotes |
|---|---|
| `dsh-emacs-add-context-region` | Active selection |
| `dsh-emacs-add-context-paragraph` | Paragraph at point, confined to one assistant reply in chat |
| `dsh-emacs-add-context-defun` | Current defun as defined by the programming mode |
| `dsh-emacs-add-context-buffer` | Accessible buffer, respecting narrowing |
| `dsh-emacs-add-context-hunk` | Current hunk in Diff mode |
| `dsh-emacs-add-context-diff` | Current file's full diff, even from inside a hunk |
| `dsh-emacs-add-context-reply` | Rendered assistant reply at point, including all its paragraphs |

The package leaves global keys free. For example, add these bindings
to your init file to keep DWIM and two explicit commands handy.

```elisp
(global-set-key (kbd "C-c a a") #'dsh-emacs-add-context-dwim)
(global-set-key (kbd "C-c a p") #'dsh-emacs-add-context-paragraph)
(global-set-key (kbd "C-c a r") #'dsh-emacs-add-context-reply)
```

The command appends an editable snapshot and leaves point below it.
A whole assistant reply, a paragraph or a selection within one reply
becomes a Markdown blockquote without a heading. A blank line keeps
your follow-up outside the quote.

Code, diffs and selections spanning multiple messages keep their source
labels and fences. Editor excerpts include the file path or buffer name,
original line numbers and range type. A modified file is marked `modified`.
Quoting an entire accessible buffer above 32,768 characters asks for
confirmation.
Later edits in the source do not change the snapshot. Existing text,
references and staged attachments stay in place. A draft starting with
`!` is protected because [local shell commands](shell-commands.md) can
execute multiple lines.

Chat excerpts stay in that chat. A [turn diff](#viewing-a-turn-diff) also
targets its originating chat's draft. For other sources, including ordinary
Diff buffers, the command reuses a top-level chat or pending draft in the
local project. If several match, choose one by buffer name. If none match,
it opens a [new session draft](#new-session-drafts) at the project root.
Outside a project it uses the source directory. With TRAMP or a remote dsh
server, choose an already open chat or draft explicitly.

Use `M-,` to return to the source and repeat for another snippet. Review
the draft and send with `C-c C-c` when ready. No global key is installed.

## Attachment staging

`C-c C-a` (`dsh-emacs-attach-file`) uses standard `read-file-name` once with
`mustmatch` t, so your normal file-name completion applies and the selected
path must exist. Each invocation appends one valid file to the current staged
list; repeat to add more. There is no multi-select picker, caption prompt or
server request during staging. Drag-and-drop keeps its `y-or-n-p` confirmation
and appends the valid files in their existing order. Clipboard commands keep
their existing behavior and feed the same list.

Lisp callers use `(dsh-emacs-attach-file file)`; the caption argument has been
removed. Put the message in the chat input and use `C-c C-c` to submit it with
all staged attachments. Blank input uses file names for delivery. If sending
fails and the composer is still empty, the original caption and attachments
return, including an empty or whitespace-only caption. Each file's
`✕` on the row drops just that file, and `C-c C-d` clears the entire staged
list. File uploads happen only at submission; the media-type and size options
above still control how files are accepted.

## Reply footer

`dsh-emacs-reply-footer-items` controls the row below a completed turn's
replies, tool/thinking cards, Deliverables and diagnostics, with one blank
line above and below it. Between rendered human messages, only the latest completed
turn with a nonempty text reply keeps its row. Copy and Fork target that
turn's last visible text reply, even when other content follows it.
The default is `(copy fork usage)`: Copy, Fork and tokens appear together on
the left, separated by dots. All items follow the configured order, including
statistics placed before actions.
Omitted items are hidden, and nil disables the whole row. Changing the option
does not automatically redraw existing rows. `C-c C-r` reconnects the event
stream but does not replay already consumed events.

```emacs-lisp
;; Default (elapsed time stays in the Completed disclosure):
(setq dsh-emacs-reply-footer-items '(copy fork usage))
;; Also show elapsed time below the reply:
;; (setq dsh-emacs-reply-footer-items '(copy fork usage duration))
;; Actions only:
;; (setq dsh-emacs-reply-footer-items '(copy fork))
;; Statistics first:
;; (setq dsh-emacs-reply-footer-items '(usage duration copy fork))
;; Hide:
;; (setq dsh-emacs-reply-footer-items nil)
```

- `copy`: copy that last reply's original Markdown, without tool cards or
  footer text. Click or press `RET` on **Copy**. The button shows **Copied**
  for one second. Existing copy keybindings retain their behavior.
- `fork`: create and open a child through that reply's durable event sequence.
  Hidden in subagent conversations; the existing command also enforces that
  restriction. The current session is unaffected.
- `usage`: sum reported input, output, cache-read and cache-write tokens
  across this turn's assistant messages/attempts, with a hover breakdown.
  These are per-turn counts, separate from the mode line's cumulative usage;
  they do not add separate compaction or delegated-child usage. If the loaded
  history lacks the turn start, or an attempt/message has no usage, the
  reported subtotal is marked `≥`. No reported counts shows `—`. Loading
  older history completes the same row without counting an event twice.
- `duration`: server `turn/end.time - turn/start.time`, including model work,
  tools, retries and user waits. Missing timestamps, reversed timestamps or
  synthetic fork endings show `—`. Historical replay never uses the current
  wall clock to invent a duration.

A completed follow-up replaces only the earlier footer in the same group:
reply text and per-turn facts remain intact. Tokens and duration belong only
to the turn whose row is shown; they are not totals across consecutive turns.
Goal notices and hidden subagent traffic are not human-message boundaries.
Interrupted or failed turns qualify when they have committed text. Streaming,
unfinished turns and turns without visible committed assistant text do not
replace the current row. Each visible footer follows its turn's content and
stays outside copied replies. See
[record 117](../postmortem/117-consecutive-reply-footer.md).

## Session and workspace controls

These default keys apply in the session list opened by `M-x dsh-emacs`:

| Key | Action |
|---|---|
| `RET` | Open the session or subagent under point; on a group header, toggle folding |
| `c` / `C` | Create a session / create with a chosen agent preset |
| `r` | Rename the session under point |
| `m` | [Mark the session read or unread](#reading-reminders) |
| `p` | [Pin or unpin a top-level session](#renaming-and-grouping) |
| `k` / `C-p` | Move up one line |
| `f` | Fork the session through its latest completed turn |
| `d` | Archive the session without deleting it |
| `u` | Restore an archived session (pick from the archive set) |
| `/` / `C-u /` | [Search session history](#searching-session-history) / choose whether to include archived sessions |
| `g` | Refresh |
| `TAB` | Toggle a group header or a session's direct subagents |
| `W` | Create a workspace |
| `R` | Rename the workspace under point |
| `D` | Delete the workspace under point |
| `M` | Reorder the workspace under point |
| `I` | Describe the workspace under point and list all folders |
| `E` | Edit the workspace's default environment folders |
| `w` | Filter by workspace; empty input clears the filter |

### Workspace folders

With dsh 0.4, a workspace has a default environment containing one or more
directory resources. The first directory is the main folder where new
sessions start; the others are additional folders available to its sessions.
A workspace header with more than one folder shows a count such as `· 2
dirs`, and its `help-echo` lists every path.

Press `I` on a workspace header or run `M-x dsh-emacs-describe-workspace`
in a chat. The command prompts for a workspace if needed. It shows the
workspace and environment IDs, main folder and all cached directories in
a read-only help buffer without calling the server.

Press `E` (`dsh-emacs-edit-workspace-folders`) to edit the default
environment. Each invocation chooses one action and applies it immediately:

- **Add folder** reads an existing local directory and appends it.
- **Make main folder** moves an existing additional folder to the front; the
  former main folder remains available as an additional folder.
- **Remove folder** removes any folder except the last one. If you remove
  the main folder, the only remaining folder becomes main. When several
  remain, choose the new main folder.

`C-g` cancels the current prompt. Emacs checks that a newly added folder
or a newly selected main folder is available on the server. Other missing
folders can stay in the list. If the only folder is missing, add a working
folder first, then remove the missing one.

If the environment changes during selection or the availability check,
Emacs abandons the edit. Otherwise it submits one complete replacement.
The folder list and main path refresh through `workspace/follow`.

Existing chats and running tools keep their current working directory.
New sessions start in the new main folder. Environments containing
non-directory resource kinds are shown by `I` but refuse `E` instead of
dropping unfamiliar resources. Older servers without environment metadata
show only the workspace's main path.

### Searching session history

Press `/` in the session list or run `M-x dsh-emacs-search-sessions`
while connected. The server searches indexed titles and conversation
history across workspaces, even with a local `w` filter active. Searches
exclude archived sessions by default. Use `C-u /` to choose `exclude`,
`include` or `only` before entering the query.

Each candidate shows a title, the matching field and a highlighted
excerpt. If several sessions look identical, the second result ends in
`[2]`, the third in `[3]` and so on. Browsing results leaves the session
list and read status unchanged. The client keeps only the first hit per
session, and hits carry no message position, so opening a hit takes you to
the session at its usual position.

| Key | Action |
|---|---|
| `RET` | Open the selected session |
| `C-g` | Cancel the search |
| `M-,` after opening | Return to the buffer where you started |

Emacs shows up to five local matches first.
It then appends results as they arrive from one server request, up to
20 more sessions by default. The server can set a lower limit. If you
don't see the session you want, narrow the query. Opening a session or
cancelling stops the search.

**Search index unavailable** means the server has no enabled search
index. While the index builds, search returns the hits available so far.
Repeat the query later to include newly indexed messages.

#### Native completion

Enter a query and press `RET`. The picker opens with up to five matching
loaded titles, or with the first results from the server if no local
title matches. More sessions appear as the search runs. Press `RET` to
open any match immediately. You can cancel with `C-g` even before the first hit.
With stock Emacs, press `TAB` to complete or list candidates. With Fido
or Vertico, move through the candidates as usual.

This works without Consult. To prefer it with Consult installed, set
`(setq dsh-emacs-session-search-use-consult nil)`. Passing a query from
Lisp, for example `(dsh-emacs-search-sessions "websocket" "include")`,
also uses native selection.

#### Live search with Consult

With Consult, you can select a matching session title as soon as you
type. When you extend the search term, Consult first checks the excerpts
already in the list, then checks loaded titles. Up to five matches stay
available with updated highlights while the server searches. Local
matching is literal and ignores case.

Consult sends the first nonblank query immediately, even for a single
character. As you type, it sends the latest query at most once every
100 ms, or more often if you set a shorter `consult-async-input-debounce`.
New sessions appear below the local matches.
Each session keeps its first row so the selection stays in place.
Editing the query cancels the old stream immediately.

The default prompt supplies the first `#`. Type `websocket` to search
the server, then `#response` to filter the received rows locally.
The full input is `#websocket#response`. The second part uses your
completion styles. Changing it sends no request. To refine a search
that reached the server limit, edit the text between the two `#` signs.

With stock Emacs completion, enter the second `#` before pressing `TAB`
to complete a result. In Vertico, use `C-n` and `C-p` to move between
candidates. Completing a result keeps the current search active. `M-p`
recalls the query and local filter you entered, even when a result
looks identical to a previous query.

Results follow the `consult-ripgrep` layout. In `title:field:excerpt`,
the session title takes the place of the file name and the matching
field takes the place of the line number. If a title hit contains the
entire title, it appears only once. Your completion interface controls
how long excerpts fit in the candidate list.

### Switching sessions

From a chat buffer, `C-c C-s` (`dsh-emacs-switch-workspace-session`) offers
other visible sessions in the current workspace; `C-c M-s`
(`dsh-emacs-switch-session`, also bound to `C-c M-l`, or a prefix argument
on the first command) offers every visible session across workspaces,
including Ungrouped. When the current session belongs to no workspace, the
first command also falls back to all cached sessions. The current session
is never offered.

The all-workspaces picker is a three-column table: session title, then a
muted `[workspace]` tag (or `[Ungrouped]` outside a workspace), then the
relative time. The tag is display-only and does not join completion labels
or filtering, so typing a workspace name does not narrow the list. Tags are
left-aligned in their own fixed column; with ordinary titles that column is
the same as the session list's default column 52. The time starts in a
second fixed column two columns after the widest workspace tag. Both columns
move right just enough when a title or workspace name is wider, and every
row uses the same columns. The workspace-scoped picker stays title-only;
within that picker, workspace names are appended to the title only to
disambiguate same-titled sessions. Session ids are never displayed: when
even the visible title collides, rows keep the same clean title and remain
separate candidates in recency order, distinguished internally by a
display-invisible ordinal suffix that still maps each pick to the right
session.

Candidates are listed most recently active first and capped at
`dsh-emacs-switch-max-candidates` while the input is empty; typing searches
the full set. Each row shows a muted relative time placed at a fixed display
column, aligned the same way as the session list. In the workspace-scoped
picker the time starts at the list's column 52, after its 46-column title
field and the two-column gap; in the all-workspaces picker it starts after
the workspace-tag column. Values are left-aligned, so `5m` starts directly
under `now` or `10mo`. Emacs positions every column itself rather than
counting padding spaces, so ASCII, mixed and wide CJK titles line up even
though CJK glyphs are not exactly two ASCII columns wide. The
`[workspace]` tag counts toward row width. Longer titles or tags are not
truncated here: the shared columns move right just enough for the widest
row or tag, with room for a leading completion icon and the two-column gaps.
The compact time format is `now`, `5m`, `1h`, `2d` and so on, captured when
the picker opens; reopen it to refresh a stale list. The time is
display-only and does not join candidate labels or filtering; sessions
without a timestamp show none.

#### Session titles in Consult

Once dsh-emacs has loaded the session list, run `M-x consult-buffer`
and type `d SPC` at the empty prompt. If your `consult-narrow-key` is
`<`, you can also press `< d`. Type part of a title and press `RET` to
open the session. Press `C-g` to leave without opening a chat.

This hidden source lists visible sessions across workspaces, most recent
first. Workspace tags are display-only. Identical titles get `[2]`,
`[3]` and so on. Browsing uses the local cache. For conversation text,
use [history search](#searching-session-history) in the session list.

To choose a different narrowing key, evaluate this after loading both
packages.

```elisp
(consult-customize dsh-emacs-consult-source-session :narrow ?D)
```

### Forking conversations

In a chat buffer, `C-c C-y` (`dsh-emacs-fork-message-at-point`) creates and
opens a new conversation through the assistant reply at point. Place point
in its text or a rendered code block; replies loaded through older-history
paging work too. The child inherits the selected reply and preceding
events, without later conversation. The original conversation is unchanged.

The reply must have been committed by the server. Live partial replies,
user messages, thinking/tool cards and the input area are not selectable
boundaries. Subagent conversations cannot be forked. This command uses
the exact inclusive `atSeq` semantics documented for dsh 0.1.7 and newer;
the server closes any open turn/step in the inherited prefix.

Session-list `f` and `M-x dsh-emacs-fork-session` select the latest completed
turn instead. Lisp callers can pass an optional event sequence as the second
argument to `dsh-emacs-fork-session` (zero is valid).

### Renaming and grouping

The same `session/rename` RPC is available without leaving a chat buffer:
`M-x dsh-emacs-rename-session` there names the session you are in (no session
picker), prefilled with its current title; outside a chat buffer it asks for
the session with completion.

Press `p` (`dsh-emacs-session-toggle-pin`) on a top-level session to pin
or unpin it. Emacs and Web share the server's pin order, newest pin first.
Use `dsh-emacs-session-pin-display` to control where pins appear.

| Value | Above Recents | Within workspaces and Ungrouped |
|---|---|---|
| `'both` (default) | Pinned group | Pins first, with a pushpin |
| `'group` | Pinned group | Usual update order |
| `'workspace` | No group | Pins first, with a pushpin |
| `nil` | No group | Usual update order |

Terminals and frames without SVG support show `PIN` in place of the pushpin.
The display option leaves server pins and the `p` command intact.
Pinned disappears when empty. Its sessions keep their workspace rows and
do not take slots in Recents. With the Pinned group disabled, Recents
includes pinned sessions in normal update order.

Recents shows the 15 most recently updated eligible sessions by default.
Set `dsh-emacs-session-recents-limit` to change the count or zero to hide
Recents. Both shortcut groups prefix titles with `[workspace]`, using the
directory basename for untitled workspaces or `Ungrouped` for unassigned
sessions. Set `dsh-emacs-session-recents-show-workspace` to nil to hide the
prefix. Changes take effect on the next list redraw, including `g`.
The `w` workspace filter adds IDs to duplicate names, including matching
directory basenames. It hides both shortcut groups. Both exclude archived
sessions, subagents, side conversations and blank sessions other than the
current one. Rows retain their workspace context for `c`, `R` and `M`.
Subagent expansion is shared between both occurrences of a session.

Workspace and `Ungrouped` groups start expanded by default. Set
`dsh-emacs-workspaces-collapsed-by-default` to non-nil to start those groups
collapsed. Pinned and Recents initially stay expanded. `TAB` or `RET` on any group
header overrides its fold state. `M-x dsh-emacs-collapse-workspaces` and
`M-x dsh-emacs-expand-workspaces` fold or unfold every group.

Subagents start collapsed beneath their parent session. `TAB` on a session
row expands its direct children; repeat on a child to reveal nested children.
Only sessions with a known nonempty child catalog show an expansion arrow;
unknown and empty catalogs show none and `TAB` leaves them unchanged without
requesting data.
`RET` opens the child through its direct parent, and `M-,` returns to the
departing list row. Child rows show activity; a running child's activity uses
the running (orange) face, and read-only children append their mode
(`one-shot` or `external`). `i` adds their id, activity and duration; use
`M-x dsh-emacs-subagent-describe` for token components. `r`, `d` and `f` are
unavailable on child rows.

Missing ancestor catalogs load asynchronously when revealing the current child,
with loading and error feedback. Other unknown catalogs can be discovered from
the parent chat using the subagent picker or `dsh-emacs-subagent-refresh`.
Empty catalogs add no placeholder row. Workspace context, child expansion and
per-window cursor positions survive refreshes. Collapsing a parent retains its
children's expansion choices.

From a local project file or directory, `M-x dsh-emacs` puts the cursor on
the matching workspace header, expands that group and centers the header in
the selected window when space permits, clearing a workspace filter. Near
the start of the list, the view clamps to the buffer boundary. Ordinary
refreshes retain the view, and late data does not recenter an unselected
window. The next user command in the list cancels any pending project or
session jump, including navigation and folding; automatic updates do not.
Matching uses the project root's canonical path, including symlinks
and project subdirectories, and waits for workspace data on a cold list.
It only runs with a local server and a non-TRAMP directory. No workspace is
created. If zero or several workspaces match, the usual active-session
navigation remains available.

With `dsh-emacs-new-session-auto-project` enabled, a new local project draft
waits for the workspace list. It uses a single match automatically or
registers the project when no match exists. If several workspaces share
the root, press `C-c C-c` in the draft to choose one. `C-g` leaves your
text and the choice pending. A retry keeps the selected workspace ID.
Creating a session from a workspace row or its chat uses that workspace
directly.

Opening the list from a chat (`M-x dsh-emacs`, `C-c C-l`) puts the cursor on
that chat's session row, even after switching back from a more recently
opened chat, and scrolls it into view. `dsh-emacs-session-jump-target` chooses
which row to select. The default `recents` prefers the Pinned or Recents
row when present and falls back to the workspace or `Ungrouped` session row.
The `workspace` setting always selects the latter. Set
`(setq dsh-emacs-session-jump-target 'workspace)` to return to project context
even when the session also appears in a shortcut group. This option does not change
explicit project-root workspace navigation described above. For a subagent,
its ancestors and the containing group are expanded.
When a session sits in a folded group, the group
is unfolded to show it, and a `w` workspace filter that
would hide the row is cleared. Refreshing the list in place (`g`, events,
auto-refresh) instead preserves point on the row you are on, without applying
the jump-target preference. If archiving or deleting removes
that row, focus moves to the next surviving row in the previous list order,
or the preceding row when none follows. Opening a list that is
already live reuses the cached rows — the server's event stream keeps them
current — and makes no session-list request. Missing ancestor catalogs are
fetched when opening the list from a child. Opening fetches a cold list.
It also refreshes stale or failed lists when the server is reachable.
Folded groups stay folded and an active `w` filter stays set.

Press `g` to refresh on demand. If opening or refreshing the list returns
HTTP 401, Emacs tries the available launch token. For an external server,
it asks for a new token if needed and retries the list read once after
authentication. The empty prompt accepts the full HTTP or HTTPS launch URL
from `dsh web` or the token alone. After `C-g` or a rejected token, press
`g` to try again. For the default server, Emacs saves the working token in
`dsh-emacs-server-auth-token` through Customize. An explicit connection
keeps its credentials separate from the saved default token.

Use `C-u M-x dsh-emacs` to paste a launch URL directly, even when the
default service is offline. Pasting a different server's URL at the list
prompt also [switches servers](server-switching.md). When creating a chat,
the URL must match the current service so the draft stays on that service.

## Choosing a session preset

Use `C` in the session list to choose a preset before creation, or set
`dsh-emacs-default-preset` to an available ID. If that preset is missing
or invalid, Emacs tries the host default once.

When the host returns `agent-preset/no-default` with available IDs, the
draft stays editable. Press `C-c C-c` to choose from those IDs and retry
creation in the same workspace. `C-g` cancels the picker and preserves the
draft. Creating the session leaves the text in the input area for you to send.

## Permission presets

`M-x dsh-emacs-set-permission` switches the current session's permission
preset (the sandbox mode + approval policy bundle). The candidate list comes
from the host's process-level `permissionPresets/catalog`, each row showing
the host's label and description, and the switch runs the `/permission`
slash command. Its result appears in the transcript as a command row.
The mode line's `permission` segment
follows the recorded event. The derived `custom` state is shown in the mode
line when the effective knobs match no preset, but is never offered as a
switch target.

dsh also exposes `permissionPresets/set`. Emacs continues
to use the command path described above. See [the RPC reference](rpc.md#419-permission-presets)
for the difference in policy notifications.

There is no default keybinding: the switch is deliberate and the mode-line
segment already reports the current value. The segment itself is a shield
icon (one cell): the dsh-web SVG shield where Emacs can draw SVG, else the
Nerd Font shield glyph when `nerd-icons` is installed, else a short token.
Set `dsh-emacs-modeline-permission-style` to `text` to show the full preset
name instead, or remove `permission` from `dsh-emacs-modeline-format-spec`
like any other segment (see [Mode-line Status](modeline.md)).

## Moving through the transcript

`Up` and `Down`, and their `C-p` / `C-n` bindings, move by visual rows:
wrapped long lines count as several rows. By default every move in the
read-only transcript lands at the beginning of the target row instead of
preserving the column. "Beginning" means the row's first displayed
character: on a wrapped continuation row that point is not buffer column
zero and `current-column` can be large. Without this, a cursor left at the
right edge of a long draft lands at the end of each earlier line; the
transcript commands move with a zero goal column directly, so they do not
preserve or recompute that right-edge column.

The behavior comes from `dsh-emacs-next-line` and
`dsh-emacs-previous-line`, which `dsh-emacs-mode-map` remaps over
`next-line` and `previous-line` (the same remapping seam Magit uses for its
line commands). A move that leaves the editable input for the transcript
goes straight to the target row's start; it does not run the
column-preserving motion first. Prefix arguments move several rows, a
negative argument reverses direction, and zero does nothing. At a
boundary, point is normalized before any error is signaled, so
`beginning-of-buffer` / `end-of-buffer` never leaves it on the structural
phantom line below the input or on the prompt icon; depending on the
distance and the end overlay, a move may instead clamp at the input end
without an error.

Inside the editable input, up and down still use stock column-preserving
editing motion, including its goal-column memory across short lines and
bottom clamping, so a multi-line draft is edited as usual. Only the move
that leaves the draft for the transcript lands at the transcript row's
start and skips the column-preserving path.

Set `dsh-emacs-line-move-to-line-start` to `nil` to restore stock Emacs
vertical motion throughout the chat buffer. Setting `goal-column` (for
example with `C-x C-n`) also keeps stock motion. `M-x next-line` and
`M-x previous-line` invoke the stock commands directly and are not
remapped, as with any command invoked by name.

## Typing from the transcript

The transcript is read-only; typing or editing from it moves point to the
composer first. `dsh-emacs-composer-typing-commands` lists the common editing
commands that get this pre-command jump and the automatic scroll to the input.
The default list includes `insert-register` and the chat paste command. Routing
runs before the command reads interactive arguments, so a register is selected
once. Commands outside the list retain their standard read-only behavior;
return to the input before using them, or explicitly add a command that edits
at point:

```elisp
(add-to-list 'dsh-emacs-composer-typing-commands 'my-insert-command)
```

Mouse commands that choose their own insertion location still use that
location; click in the editable input to paste with the mouse. See
[decision 168](../postmortem/168-composer-command-boundaries.md) for the routing
boundary and the rejected generic interception approach.

Model-bound messages trim leading and trailing whitespace for the sent text,
transcript echo and prompt history. A failed submit restores the original
draft, including its whitespace, unless a newer draft has taken its place.
Text-only prompts enter history when you send them. If a send fails after
you start typing again, use `M-p` to recall the earlier text and `M-n` to
return to your draft. Prompts with attachments stay out of text history.

## Goal actions

The composer shows the session's current goal above the input; when a message
is queued, its preview sits above the goal row, still above the input. Goal
actions are available as inline buttons on the Goal Row, via `M-x`, or by
binding the optional `dsh-emacs-goal-map` prefix (not bound by default so
`C-c C-g` keeps Emacs's `keyboard-quit` behavior):

```emacs-lisp
(define-key dsh-emacs-mode-map (kbd "C-c M-g") dsh-emacs-goal-map)
```

| Key in `dsh-emacs-goal-map` | Command | Action |
|---|---|---|
| `p` | `dsh-emacs-goal-pause` | Pause the goal |
| `r` | `dsh-emacs-goal-resume` | Resume the goal |
| `e` | `dsh-emacs-goal-edit` | Edit the objective |
| `d` | `dsh-emacs-goal-clear` | Clear the goal |
| `a` | `dsh-emacs-goal-actions-toggle` | Toggle inline action buttons in this buffer |
| `?` | `dsh-emacs-goal-describe` | Show the full objective and blocked reason |

`dsh-emacs-composer-goal-actions` controls whether inline action buttons are
shown by default. Hiding them leaves the keyboard commands available. When
Emacs cannot draw SVG, the inline cells use text fallbacks: `||` pause, `▶`
resume, `✎` edit and `✕` clear.

Steering items take priority in the Next Message preview. Hover for the full
text. Click or press `RET` on the up arrow to resume an idle queue or steer
the previewed message into a running turn. This is the same action as
`RET` in the [queue menu](#queue-and-job-menus). Use `✎` to edit text-only
messages in the minibuffer or `✕` to delete a message. The controls appear
once the server confirms the queued item.

## Reading reminders

In the session list, press `m` (`dsh-emacs-session-toggle-unread`) to mark
an unread session read or leave a reminder on a read session. A blue dot
indicates an unread completion, a red dot an unread failure. The orange
running dot takes priority while the main session or any direct subagent
is running, even with the subagents collapsed. Pinned, Recents, workspace
rows and the `i` details all show the same status. Sending and interrupting
still depend on the session's own turn.

Emacs acknowledges a completed turn when the end of the transcript is
visible in the selected chat with frame focus. A background buffer or a
window scrolled back in history keeps the reminder. Automatic acknowledgement
preserves a manual reminder. Press `m` again to clear it.

Clients connected to the same Host share reading records. Restarting the
Host clears them. The list remains usable if the reading stream is unavailable.

## Continuing a failed generation

When the server marks a failed turn as recoverable, **↻ Continue** appears
beside **This turn failed**. If the button would crowd the title or error
code, it appears below the details. Folding the details keeps it visible.
Press `RET` on the button, click it, or run
`M-x dsh-emacs-continue-generation` in that chat. The command starts a new
turn using the existing conversation. The transcript shows **Continuation
requested** when the server records the request.

The chat must be connected and idle, with no submission in progress,
queued message or pending user steer. The action is unavailable in
subagent chats. Typing a draft or staging files is fine. They stay in
the composer for your next message. `C-c C-c` keeps its usual behavior.

The server decides which failures qualify, including some timeouts,
connection failures and rate limits. A manual stop does not qualify.
Each continuation makes another model request with normal token costs.
The model may repeat work or tool calls. Check any changes already made
before continuing a task with side effects.

## Queue and job menus

`C-c C-q` opens the pending-message list. Type to filter it or use your
completion frontend's normal navigation. Press `RET` or `C-c s` on an entry.

- **While idle**, the server resumes the whole queue in its original order.
  Choosing a later message keeps it in place. Images and files stay attached.
  Emacs leaves your draft, staged attachments and input history untouched.
  This needs `session/resumeQueue`, available in dsh 0.4.0-rc.2. If the server
  rejects the request, Emacs reports the error and leaves the queue intact.
- **During a turn**, the selected message moves into the running turn before
  the next step. A message already marked `[S]` needs no further action.

`C-c e` edits a text-only message. Editing replaces the entire content, so
messages with images or files cannot be edited. `C-c d` deletes an entry.
`C-c x` deletes the whole queue after confirmation, even without a matching
entry. If an item changes or disappears during selection or editing, reopen
the menu to review the latest queue.

`C-c C-j` opens the background-job list, with live jobs first. `RET` shows
the selected job's output. `C-c k` stops it after a confirming `k` within
`dsh-emacs-jobs-kill-arm-seconds`; `C-c r` refreshes the roster without
selecting a job. Leaving the output mode stops that subscription. Closing
the chat or changing its major mode closes all job views it still owns.
`C-g` cancels a picker or confirmation. Plain letters never
trigger menu actions. To go directly to an output picker in a chat, run
`M-x dsh-emacs-jobs-show-output` with a populated roster.

## Markdown responsiveness

`dsh-emacs-stream-markdown-limit` defaults to **8192 characters**. Reply text
still appears through the normal stream batching. Once an unfinished line
exceeds this pending range, its new Markdown remains literal until a newline
or the final message. Smaller lines keep their existing live styling.

Large ready regions are prepared after at least **0.1 seconds of idle time**,
checked by a one-shot timer every 0.1 seconds while work is pending, one
reply per callback. User input interrupts preparation; visible text remains
intact and a later idle period retries. The complete result then replaces the
pending region. Large final-only replies and history messages use the same
path. Read-only protection and event navigation are present before styling.

Set the option to **nil** to disable automatic deferral for new work. This is
a character threshold, not a guaranteed frame-time budget: publishing the
result, property installation, GC and redisplay still take synchronous work.
An interrupted attempt may repeat computation; a formatting error is reported
and leaves the raw reply visible. See
[decision record 036](../postmortem/036-bounded-stream-markdown.md).

## Math previews

`dsh-emacs-markdown-latex` defaults to `nil`. To preview formulas in new
assistant replies and reloaded history, install
[`mathjax`](https://elpa.gnu.org/packages/mathjax.html) with
`M-x package-install RET mathjax RET` and evaluate

```emacs-lisp
(setq dsh-emacs-markdown-latex t)
```

Use graphical Emacs 29.1+ with SVG support. Check that
`M-: (executable-find "node")` returns a path. MathJax runs locally in
Node.js and understands a subset of TeX. No TeX installation is needed.

Inline `$x^2$` and `\(x^2\)` stay on one line. Use `$$...$$`, `\[...\]`
or environments such as `align`, `equation` and `pmatrix` for display math.
Escape literal dollars as `\$`. For ambiguous expressions starting with
a number and a space, prefer `\(...\)` to avoid the currency heuristic.

Each closed formula can appear while the reply continues. The
[Markdown size threshold](#markdown-responsiveness) still applies.
Copying preserves the formula source. Formulas stay as text inside code,
when a dependency is missing or if conversion fails.

In a Markdown table, previews start when the table ends. Once MathJax
has answered for every formula in that table, its columns adjust together.
Text in a mixed cell can wrap around a formula. Each formula stays intact,
so a particularly wide formula can make the table wider than the window.

To turn off previews, set the option to `nil` and reopen the chat to
remove existing images.

## Desktop notifications

`dsh-emacs-enable-notifications` (default **t**) posts a desktop notification
when a submitted run completes or fails, or when a question or approval
request arrives, and its chat is not visible on a focused frame. Stopped
turns and replayed events stay silent. Set the option to **nil** to keep quiet.

Clicking the notification returns to that session when the backend supports an
action:

- **GNU/Linux (D-Bus)**: dsh-emacs registers an `Open session` action through
  `notifications-notify`. The desktop notification service must advertise
  action support; otherwise the banner still appears but has no action.
- **macOS**: install
  [terminal-notifier](https://github.com/julienXX/terminal-notifier)
  (`brew install terminal-notifier`) and keep an Emacs daemon/server running
  with `M-x server-start` (this is the Emacs server, separate from the dsh
  server). The click runs `emacsclient` to select the chat and activates the
  Emacs bundle (`org.gnu.Emacs`). Without terminal-notifier, or without the
  Emacs server, the banner still appears through Emacs itself but clicking
  only activates the application.

The action reopens the chat even after its buffer was killed, using the
session cache for ordinary sessions and the direct parent's catalog for child
conversations. A child needs no session summary, but must still have a cached
catalog entry to recover its address. If that entry or the ordinary session
is no longer available, the click reports that the session is unavailable.

## Approval prompts

Each tool permission request appears in its chat. The card shows the reason
and, when the tool call is available, the command or arguments. A request
can arrive while you are typing in another buffer or using the minibuffer.
Background chats use the [desktop notification](#desktop-notifications)
setting. The session list marks each affected chat with `[Approval]` until
its last request is resolved or withdrawn.

Press `C-c y` (`dsh-emacs-approve-tool`) to allow once or `C-c n`
(`dsh-emacs-reject-tool`) to reject. With point anywhere on a permission
card, the keys act only on that card. A card that is sending or already
closed cannot redirect your decision to another request. From the composer
or elsewhere in the transcript, the keys act on the oldest request in
this chat that still has buttons. Your draft and cursor position in it
are preserved. The shortcuts take precedence over global bindings such
as a `C-c n` prefix only while this chat has an actionable approval
(pending or awaiting retry), not while a decision is sending.

You can also click **Allow once** or **Reject**. From an empty composer,
press `TAB` to visit the first visible approval button. Use
[`TAB` or `Shift-TAB`](#chat-button-navigation) to move between decisions
and `RET` to submit. Typing `y`, `n` or `C-g` elsewhere leaves requests pending.

Each card waits for the server to acknowledge the decision before showing
**Approved** or **Rejected**. On failure the buttons become available again.
Check `*Messages*` for details before retrying.

Closing a chat keeps requests you already received and their `[Approval]`
marker. Reopen the session on the same connection to answer them. The
host can still withdraw requests while the chat is closed. Disconnecting
expires the actions. New requests arriving while the chat is closed pass
to the next client.

Approved, rejected, withdrawn and expired cards collapse to a single line.
Click the heading or press `RET` on it to show or hide the reason and any
command or arguments displayed when the card closed. A card without
details stays on one line.

Reopening a session or loading earlier rounds restores read-only cards
for recorded decisions. If a decision arrives after the chat opens, the
card appears then unless a matching live card already covers the request.
History contains the original reason, which can
differ from the localized text on a live request. The command is shown
when the corresponding tool call is available. A record without a known
decision cannot be used to grant permission.

`dsh-emacs-approval-language` selects the language of approval reasons supplied
by a dsh 0.2.0 host. Its default, **nil**, uses the first nonempty value from
`system-messages-locale`, `LC_ALL`, `LC_MESSAGES`, and `LANG`, then English.
Set a language tag explicitly when your preferred reading language differs
from the editor's message locale:

```elisp
(setq dsh-emacs-approval-language "zh")
```

Lookup tries the full language tag, its base language, English (`en`), then
the original `reason`. Tags are case-insensitive; underscores and POSIX locale
suffixes are accepted (`zh_CN.UTF-8` selects `zh-cn`, then `zh`). Empty or
invalid translation values are skipped. Older hosts without localized reasons
keep displaying their original text.

The card and notification share the reason selected on arrival. Notifications
prefer the command when available. The option affects host-provided reasons
only. Commands, button labels and saved audit records keep their original text.

## `ask` question prompts

If you close a chat before finishing a question group, reopen it on the
same connection to answer from the first question. This also works for
questions already queued behind another prompt. Closing the chat discards
partial answers. The server can still withdraw the request or let its
deadline expire. Pressing `C-g` explicitly abandons the group.

Each question is one minibuffer read. The question text is the prompt, the
options are the completion candidates, and each candidate carries its own
description as a completion annotation (visible in the `*Completions*`
buffer or in the frontend's list), styled with `dsh-emacs-meta-face` — the
same face the transcript's ask card gives it, rather than whatever
`completions-annotations` default the frontend would otherwise apply.
Nothing is toggled in place and the reader never reopens, so the menu can
neither flicker nor reorder.

| Key | Single choice | Multiple choices |
|---|---|---|
| typing | Narrows the candidates as usual | The answer itself, comma-separated |
| `RET` | Accept the chosen candidate | Submit every comma-separated value |
| `C-c C-s` (default) | Skip the question | Skip the question |
| empty input | Skip the question | Skip the question |
| `C-g` | Abandon the whole question group | Abandon the whole question group |

Multiple choice uses Emacs' standard `completing-read-multiple`: type the
options separated by `crm-separator` (default `,`), for example `2,3` or
`alpha,beta`. Both the number and the label work — the number is part of the
candidate, and a bare number addresses the option at that position — so
either form round-trips to the same answer. Values are submitted in the order
the question offered the options, not the order they were typed. The prompt
says `2,3 or names, or your own text; empty = skip`. An unambiguous
prefix of a label resolves to it (`alph` finds `Alpha`); an ambiguous prefix
is not guessed and instead becomes the answer text, exactly like an
unmatched input at any Emacs completion prompt — there is no separate
"type an answer" candidate, the reader's text *is* the answer.  A
single-choice question accepts exactly one value.

The skip shortcut is controlled by `dsh-emacs-question-skip-key`; nil disables
it.  It uses a prefix key because the reader's text is the answer, so a bare
letter would make that letter untypable. Questions without options read free text directly and skip on empty input.

`dsh-emacs-question-help-display` controls the echo-area detail:

| Value | Display |
|-------|---------|
| `echo-area` (default) | The question's own detail in the bottom echo area, without message logging |
| `nil` | No detail; answering is unchanged |

```elisp
(setq dsh-emacs-question-help-display nil)
```

Only the question's detail goes to the echo area; option descriptions ride
along with their candidates instead, so they do not compete for that space.
Command errors and status messages take priority. On exit, cleanup removes
only the question's own message and preserves an unrelated message that has
replaced it.

### Blocking questions with a deadline

Some requests, including Computer Use prompts, can expire while you are
busy in another minibuffer. The chat mode line and the question prompt
show the remaining seconds once the server supplies them. **Timed question**
means Emacs knows there is a deadline but has no duration yet.

Press `C-c C-t` (`dsh-emacs-hold-question`) to remove the deadline for
this question. In the minibuffer it targets the question you are reading.
In the chat it targets the oldest question still under a deadline.
Your text stays in place. Wait for **No deadline** before taking extra
time. This action leaves the answer and any permission decision to you.
If the server withdraws the question, the prompt closes and no late
answer is available.

### Timed questions (dsh 0.2.0)

A dsh 0.2.0 `ask_user_question` call may carry a foreground window (120
seconds by default). While the prompt is on screen Emacs holds the host's
foreground wait, so the window cannot expire and discard what you are typing.
Submitting keeps that protection until the host responds.
If the window does close before an answer — for example because the question
was queued behind another session's prompt — the question becomes **pending**
instead of lost:

- the transcript's ask row reads `Ask question · pending`, and its expanded
  body keeps the questionnaire and names the recovery command;
- `M-x dsh-emacs-answer-question` (`C-c C-p`) lists the session's pending
  questions (one call is answered directly; several are chosen by their first
  question), asks them with the same reader, and submits the batch as a late
  reply. Incoming questions wait until this picker and reader close,
  including when you cancel with `C-g`. Approval cards appear independently.
- when the host records that reply the original card completes to
  `N/M answered` with the chosen options marked, and the answers also arrive in
  the transcript history on the next open or when loading older messages.

If another client answers the question before your reply is accepted, Emacs
reports that it is no longer waiting for an answer instead of reporting success.

The pending state comes from the host's `userQuestions` projection, so a
question asked while Emacs was disconnected is still answerable. On dsh 0.1.7
there is no timed mode and none of this appears.

`M-x dsh-emacs-question-preview` runs a local three-question sample batch
through the same reader — a multi-select with option descriptions, a
single-select, and an option-less free-text question — so it also shows the
`Question N/M` framing. It honors the display setting, sends no RPC, and
prints the whole batch's answers when you finish.

## Adding providers

`M-x dsh-emacs-add-provider` configures the connected dsh server without
opening a settings buffer or requiring an active chat session:

1. Select a catalog provider with completion, or type a new route name such
   as `my-gateway` (lowercase letters, digits and hyphens; start with a letter).
2. Enter the base URL. For a catalog provider, empty input keeps its default.
3. For a new custom route, select a protocol from the server's supported
   choices and enter one or more comma-separated model IDs. For a new catalog
   provider, leave model IDs empty to keep its built-in catalog.
4. Enter the API key in the password minibuffer. Empty input keeps an existing
   credential, or leaves provider-native authentication in use when none is
   configured. The prompt identifies the credential being replaced.

Completing the prompts saves the provider. `C-g` before submission cancels
without writing. `C-c C-m` in a chat buffer fetches the model catalog afresh,
so newly added models are available without restarting Emacs. This does not
automatically change any session's selected model.

Re-selecting an existing provider edits only its endpoint and API key; its
model definitions, protocols, custom headers and other fields are preserved.
An empty endpoint keeps the current value. Use the configuration-file or Web
entry for those advanced fields, including model capabilities and reasoning.

This command supports the pi-ai provider configuration shape, including
renamed settings namespaces. Other provider families and OAuth/account login
flows continue through `M-x dsh-emacs-open-web`. It uses the server's settings,
provider-directory and credential APIs; a read-only or unsupported server
reports an error instead of writing local configuration files.

API keys go to dsh's credential store; provider settings contain only the
credential reference. Settings are saved with the revision read at command
start: a concurrent change is rejected, and the key is not written. The
profile is saved before its key. If that second write fails, the command
reports partial success; re-run it, select the saved provider and enter the
key again. A changed server URL stops subsequent writes. Transport failures
can leave a write's outcome uncertain; inspect the original server before
retrying. Neither profiles nor credentials are automatically rolled back.

## Editing dsh configuration

Run `M-x dsh-emacs-edit-config` and select the existing configuration file
actually used by your dsh service. The command opens it with `find-file`,
using your normal major mode, completion, undo and save behavior. Save with
`C-x C-s`; dsh owns loading and validation, including when edits take effect.
The command does not install save hooks, send configuration RPCs or restart
the service, and works while the service is offline.

The selected path is remembered separately for each server base URL during
this Emacs session. `C-u M-x dsh-emacs-edit-config` chooses another file,
including when the remembered file has moved or the same server address now
uses a different configuration. Cancelling or failing to open a replacement
keeps the previous choice. No choice is written to your Emacs configuration.

The file location is not discovered or assumed to be `~/.dsh/settings.yaml`.
For a remote service, enter the actual TRAMP path, for example
`/ssh:user@host:/path/to/settings.yaml`; an HTTP address is not an SSH mapping.
Without filesystem access, use `M-x dsh-emacs-open-web` instead.
There is no default keybinding or additional package dependency.

## Server options

The full server bootstrap behavior lives in `dsh-emacs-server.el`:

```elisp
(setq dsh-emacs-server-auto-start t)         ; spawn `dsh web --no-open' when nothing answers at `dsh-emacs-base-url'
(setq dsh-emacs-server-start-on-init nil)    ; eager background start 1s after after-init-hook
(setq dsh-emacs-server-wait-seconds 30)      ; how long to wait for the server to become ready
(setq dsh-emacs-server-install-command
      '("npm" "install" "-g" "@deepseek-ai/dsh@0.4.0-rc.2"))
```

Remote deployments need nothing special: a non-loopback base URL is only probed
for reachability — dsh-emacs never spawns or installs a local server for it.
HTTPS base URLs (including `https://user:pass@host` Basic-Auth endpoints) are
probed through TLS.

The package owns at most one managed server process. Its launch token and
startup wait apply only to the endpoint it was started for. A reachable
external endpoint does not stop that process; `dsh-emacs-server-stop` still
stops the registered managed process even if `dsh-emacs-base-url` has changed.
If another endpoint needs a new managed process, stop the old one explicitly
first. A refused start preserves its process and output buffer.

`dsh-emacs-server-stop` also invalidates startup work already in progress,
including an installation or token prompt and queued list/init polling, even
if no managed process has launched yet. Returning from an old prompt does not
resume that attempt. A later start or command can start a fresh attempt at the
same address. Pending asynchronous readiness reports cancellation when its
response or next poll arrives; its existing timeout still bounds cleanup if
the service never replies. Stop does not terminate an external service.

Pending RPC/upload responses from before stop are also treated as failures,
even at the same address with the same cookie. Their callbacks still settle
local state, but cannot start another request as part of the cancelled chain.
This does not undo an operation the server has already accepted. Command/skill
prefetch skips its queued fetch after stop, an endpoint change or closure of
the originating buffer. Stop does not synchronously cancel all HTTP sockets;
pending responses release their buffers when they arrive.

To switch services, paste the launch URL with `C-u M-x dsh-emacs`, use
`dsh-emacs-disconnect` followed by the public
`dsh-emacs-connect` API, or the optional `dsh-emacs-switch` profile command.
Disconnect protects drafts and pending writes, closes service buffers and
clears connection state; it leaves server processes running. See
[Switching services](server-switching.md) for setup, callback semantics,
read APIs and cleanup retries. After disconnect, `M-x dsh-emacs` reconnects
to the configured running service. The reconnect prompt accepts its token
or its full launch URL. Background work remains offline. Changing
`dsh-emacs-base-url` alone leaves old work running.

### Checking the local CLI

The [upgrade steps](../README.md#upgrading-dsh) replace the CLI in the
active Node.js installation. The install prompt only appears when Emacs
cannot find `dsh`. Changing `dsh-emacs-server-install-command` leaves an
existing CLI untouched.

In a local buffer, evaluate each expression with `M-:` to see the executable
and version Emacs would use for a new server.

```elisp
(executable-find "dsh")
(car (process-lines "dsh" "--version"))
```

If the first expression returns `nil` or the path points to an older nvm
installation, compare it with `command -v dsh` in the upgraded shell.
Emacs finds `dsh` through `exec-path`, and the npm launcher finds Node.js
through `PATH`. Running `nvm use` in a terminal leaves an existing GUI or
daemon's environment unchanged. Start Emacs from the upgraded shell or
update both paths in its startup configuration.

### New session drafts

`dsh-emacs-new-session` and the session list's `c` / `C` commands open an
editable draft before waiting for the host. The chosen directory, workspace
and preset are captured at invocation. Server readiness and first-use workspace
creation run asynchronously; missing CLI installation or an unknown launch
token can still require user interaction.

The draft becomes a chat in place after creation, preserving text and cursor.
Use `dsh-emacs-draft-mode-hook` for editing integrations that currently target
only `dsh-emacs-mode-hook`.

Completion and session commands become available then; pending drafts never
target the previously opened chat. The response does not select the buffer if
you have switched away. On failure, `C-c C-c`
(`dsh-emacs-retry-session-creation`) retries the same session identity without
sending the draft. A workspace creation failure keeps the draft for retry
instead of silently creating an ungrouped session. Closing a draft stops local
waiting; creation already accepted by the server can still finish and appear
in the list. See [decision record 111](../postmortem/111-asynchronous-session-drafts.md).
