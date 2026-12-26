# Subagent Integration

Expand children in the session list or
select them through the minibuffer, then open their ordinary chat buffers
with a direct-parent address. Xref owns
return history. There is no dedicated tree buffer, browser keymap or timer.

The protocol prerequisite was verified against installed dsh 0.2.0-rc.2:
`session/projections` accepts running and settled child ids without activating
an Agent. The original real-server E2E passed history paging, continuation,
stop and reconnect recovery. The minibuffer real-Emacs E2E passed **33 checks**. It drives the real minibuffer
and checks return to the originating chat position and other-window selection.

On 2026-10-18, dsh 0.2.1-rc.2 passed the standard 28-check E2E and a focused
creation/projection probe, including a real `migration-required` response from
an existing legacy Session. That probe rejected the cached hints without
migrating the Session. External-child guards have unit coverage; external
delegation was not exercised live in this run.

Decision records: [075](../postmortem/075-subagent-conversations.md) for protocol
and capability boundaries; [076](../postmortem/076-subagent-minibuffer.md) for
the minibuffer workflow; [077](../postmortem/077-session-list-subagents.md)
for inline session-list expansion and
[078](../postmortem/078-session-list-row-updates.md) for bounded row updates.

## User workflow

In the session list, `TAB` expands or collapses a session's direct children.
Only known nonempty catalogs show an expansion arrow and respond to `TAB`.
Unknown and empty catalogs stay unchanged; `TAB` does not fetch them.
Child rows are indented and show activity, plus the mode for read-only
children; `TAB` on a child expands another level, and `RET` opens through that
child's exact direct parent.
`TAB` on workspace headers retains its existing workspace-folding behavior.
Opening the list from a child reveals its ancestors and focuses its row.
Refreshing preserves child expansion and each window's selected row.

Missing ancestor catalogs still load when needed to reveal the current child,
with loading and error feedback. To discover other unknown catalogs, open the
parent chat and use the subagent picker or `dsh-emacs-subagent-refresh`.
Empty catalogs add no placeholder row. Cold children remain navigable without
a session summary; rename, archive and fork are refused locally. `i` shows
child details. dsh 0.2.1 external entries remain visible, but have no local
conversation: opening or interrupting them is refused, and the picker does
not fetch their projections.

From a chat, run `M-x dsh-emacs-list-subagents` or click the mode-line child
count. Standard `completing-read` lists the conversation's **direct children**:

```text
Subagent (1 running): ● explore-cache  running  192.0s
                      ✓ review-diff    completed  one-shot  8.1s
```

Each row starts with a status glyph: orange `●` running, muted `○` idle,
`✓` completed and `?` unknown; the prompt counts running children. Frontends
that show annotations instead of affixes put the same marker at the start of
the right-hand annotation. The full id appears only when children share a
label; the mode appears only for read-only children (`one-shot` or
`external`), since continuable is the normal case. Token totals live in
`M-x dsh-emacs-subagent-describe`.

Use the user's configured completion frontend and its ordinary navigation,
filtering and completion keys. `RET` enters the selected chat; `C-g` cancels
without navigation or an xref entry. Full ids disambiguate duplicate labels.
`C-u M-x dsh-emacs-list-subagents` opens the chosen child in another window,
honoring Emacs display rules. No extra chat prefix or minibuffer action map
is installed.

When a child talks to the parent, the parent transcript attributes the turn
with dsh web's collapsed trigger row. A `send_message` relay shows
**Task message received**. A settlement shows the recorded outcome, such
as **Subagent run completed** or **Subagent run failed**. A missing or
malformed reason gives **Subtask status updated**. The row shows the event
clock and `RET` unfolds the recorded notice. The row remains visible
above the turn's **Completed in …** summary whether the child was admitted to
a new turn or steered into step 1 of an idle one, so a child-driven reply is
never presented as unprompted. Mid-turn, canceled and requeued injections
stay hidden.

Run the command again **inside a child** to select its children. This avoids
fetching an entire descendant tree and keeps the direct parent unambiguous.
`M-,` returns to the actual originating buffer and position. The separate
`dsh-emacs-subagent-open-parent` command opens the direct parent; it is not a
replacement for navigation history.

`dsh-emacs-subagent-stop` uses the same picker and a standard confirmation to
stop a known running continuable child. Inside its chat, `C-c C-b` uses the
existing interrupt gesture. `dsh-emacs-subagent-describe` chooses a child and
opens standard help with its identity and token breakdown. These are named
commands, not additional minibuffer key bindings.

`dsh-emacs-subagent-refresh` refreshes the current conversation's cold
projections and root availability. A missing root catalog is fetched when
opening the picker; failures are reported distinctly from an empty catalog.
Known catalogs are reused. Missing child metrics are fetched asynchronously;
annotations use the available state when the completion frontend renders them.
There is no periodic redraw or polling. A `migration-required` response reports
that the conversation must be opened first. Its cached hints never become
sequenced cells or a ready catalog; async reads retain the explanation in the
existing error state (the session-list error row exposes it in its tooltip).
Normal follow can migrate the conversation, after which reads can be retried.

## Mode line and child input

The child count uses a 1px SVG with a brain above three downward branches in
the existing muted `dsh-emacs-modeline-face`, with the total alone beside it.
Without SVG support, it falls back to `nerd-icons`' `nf-md-source_branch`,
then `Sub`. `Sub3` means
three direct children; the running count is in the tooltip and activity is
shown in completion annotations.  While the connection is live and at least
one direct child is running, the icon and the child count pulse together
between the muted tint and the running orange, roughly once a second, instead
of adding a separate spinner.  The pulse is a motion-line clip in the
`dsh-subagents` slot (about 1.2s per cycle), so motion-line must be installed;
without it the icon and count keep their static tint.  It stops when the last
child settles or the connection drops; a stale running flag on a disconnected
connection never animates.  While a direct child still runs after the parent
turn ends, the parent chat's whale animation and activity clock also continue.
The whale requires both the host and chat connections: disconnecting the chat
clears its child activity, and the next follow snapshot restores it from the
current catalog even when the projection watermarks have not changed.
Only an SVG-capable display repaints the icon (the
`nerd-icons` and `Sub` fallbacks stay static), and the slot is buffer-local,
so a child conversation's own indicator animates independently.
Empty catalogs have no count
indicator. A child chat also displays its direct parent, label and mode.

Continuable children accept text through `C-c C-c`, with existing queue/steer
semantics (`C-u C-c C-c` steers). Input requires explicit current-generation
availability of the **root Agent**. An inactive intermediate parent does
not block input. One-shot and unknown-mode conversations stay read-only,
as do children with unknown or unavailable roots. Disconnect closes input.
Reconnect invalidates old availability and refreshes summaries before reopening
eligible composers. Stop is independent of root availability.

The entry point owns a buffer-local address and read-only presentation flag.
Opening a child and reconstructing the input region reapply `buffer-read-only`;
when input becomes eligible, ordinary transcript text properties continue to
protect history. Composer renders the reason. **Read-only is presentation;
command/submission guards are the enforcement boundary.**

## Protocol contracts

The [0.3.0-rc.4 RPC reference](rpc.md#414-subagent-controls) lists
the complete argument shapes.

| Operation | RPC | Address or request |
|---|---|---|
| Follow and page | `session/follow`, `session/events` | `{kind:'subagent', parentSessionId, childSessionId, mode}` with the direct parent, including for grandchildren |
| Inspect projections | `session/projections` | `{request:{sessionId}}` for a passive read |
| Prompt | `subagents/prompt` | `request` contains `childSessionId`, `requestId`, `delivery`, `content` and optional `clientTimeZone` |
| Stop from chat or picker | `subagents/interruptByUser` | Flat `{childSessionId}` |
| Change model or effort | `subagents/selectModelByUser` | `request` contains `childSessionId`, `provider`, `model` and optional `reasoningEffort` |

The Host authorizes each control against the child. A live root can restore
a continuable child even if its direct parent is inactive.
An interrupt receipt only confirms admission. Wait for actual settlement
before clearing the busy state.

A catalog entry can have unknown mode until its identity projection arrives.
The Host also supplies optional names and the latest closed turn's end time.
External entries have no local Session. Only `origin:'subagent'` denotes a
delegated child. Side conversations and existing Rewind replacements use ordinary
Session addresses even when a parent ID is present.

## State and ownership

`dsh-emacs-subagent.el` owns an equal hash keyed by session id. Each value is a
plain plist:

```elisp
;; :cells    alist: projection key -> dsh-protocol-subagent-cell
;;           subagentCatalog / subagent / subagentTiming / tokenUsage
;; :state    nil / ready / loading / error
;; :request  generation-scoped cold-read token, nil after completion
;; :error    remote error body or local decode/migration explanation
```

Cells retain `seq`, presence and the decoded payload independently. Control
baselines and follow snapshots use `asOfSeq` as a cut for all four keys,
including absent values. Deltas advance only their own key. A strictly newer
watermark wins; an older cold result cannot erase newer activity-independent
usage or identity. Cells survive without an open chat buffer and across
reconnects.

Cold refresh requests are deduplicated by their request token. A live catalog
update cannot prematurely clear the in-flight state. Asynchronous callbacks
belong to a host-owned hidden buffer, so closing the originating chat cannot
strand loading state. Generation changes invalidate stale responses. The
picker's initial synchronous read also checks the generation before applying
its response; cancellation cannot later open a minibuffer from a callback.

The session cache supplies live activity and availability separately:

- `agent-available` is `t`, `:unavailable`, or `nil` (unknown). Missing fields,
  placeholders and old-generation rows must not be mistaken for explicit
  unavailability.
- `api-session/added` upserts running, blank, availability and updated-at.
  Existing context pressure, model selection and title projections remain
  intact: summary projection hints do not replace authoritative cells.
- `api-session/status` updates running; `api-session/removed` removes the row.
  A retained child with no summary has unknown activity, while durable
  completion remains independently known from its timing cell.
- Reconnect shares the directory's `session/list` read. A separate parent
  check tracks changes only while its request is outstanding. A status frame
  protects running while allowing availability to refresh. A full summary or
  removal protects both fields. A new directory supersedes the pending check.
  See [decision 200](../postmortem/200-session-summary-refresh.md).

| Owner | Responsibility |
|---|---|
| `dsh-emacs-protocol.el` | Wire constructors, direct-parent addresses, cell/baseline decoding, tri-state availability and cross-module structs |
| `dsh-emacs-subagent.el` | Sequenced store, cold reads, availability gates, completion candidates/annotations, parent/child navigation and count indicator |
| `dsh-emacs-session.el` | Inline child rows, buffer-local expansion, direct-parent row actions and current-child reveal |
| `dsh-emacs-tokens.el` | Arithmetic over decoded cumulative token usage |
| `dsh-emacs-events.el` | Control/follow projection dispatch, summary upserts and reconnect generation lifecycle |
| `dsh-emacs.el` | Session directory and summary merging, addressed open/page/prompt/stop, input read-only presentation and command boundaries |
| `dsh-emacs-composer.el` | Input-unavailable notice |
| `dsh-emacs-modeline.el` | Indicator placement in native and Doom mode lines |

The existing session list owns its child expansion and row identities; there
is no separate tree mode or display timer. Xref's public marker stack is sufficient; a full
`M-.` backend is not installed. On Emacs 28.1 the default return command is
`xref-pop-marker-stack`; Emacs 29+ may use `xref-go-back`. Existing
user bindings are left intact.
Revisiting an already open child records the departure immediately; the first
visit records it after the follow snapshot succeeds. Returning to the parent
adds one entry, so `M-,` can return to the child too.

## Metrics

`tokenUsage` is a **cumulative session projection**. Its wire input key is
`uncachedInputTokens`, not `inputTokens`. Protocol decodes uncached input,
output, cache read and cache write; tokens owns their total. The details
command (`M-x dsh-emacs-subagent-describe`) exposes the four components; the
picker does not show the total. It is neither a billing estimate nor the chat
mode line's `assistant/message` accumulator; never add snapshots into that
accumulator.

Duration adds `settledMs` to the active segment. Only a connected, running
child advances against local time; otherwise the segment stops at
`active.through`. Completion annotations update when rendered by the frontend,
not on a custom clock.

## Capability guards and limitations

All child buffers reject ordinary session mutations locally:

| Operation | Child behavior |
|---|---|
| Model and reasoning effort (`C-c C-m`, `C-c C-e`) | [Select for this child](model-picker.md) when continuable and the root is available |
| Permission selection, rename, fork, archive/unarchive | Reject |
| Slash commands, skill gestures and shell dispatch | Reject |
| Goal mutation and plan decisions | Reject |
| `C-c C-p` late question answer | Reject; host requires the exact live root Agent |
| Attachments, clipboard image staging and attached submission | Reject; this client exposes text-only child follow-up |
| Queue edit/steer/delete/delete-all/send-now | Reject at the update boundary; queue viewer installs no chooser action map |
| History, copy and navigation | Available |
| Text queue/steer | Only continuable children with an explicitly available root |
| Stop | Only continuable children, independent of root availability |

The client treats legacy one-shot histories as read-only. It checks the
mode locally before requesting a stop. The interrupt RPC carries only the
child ID. The host accepts image content on child prompts, while Emacs
currently sends text. Child sessions appear beneath their parents, and
the picker operates one level at a time.

## Verification

Unit tests cover independent sequence cuts, cold-read deduplication/retry,
stale generation responses, summary merge semantics, availability transitions,
read-only presentation, command refusal, prompt/page addresses and metrics.
Picker tests cover duplicate labels, annotations, cold errors versus empty
catalogs, catalog reuse, cancellation and direct-parent/other-window selection.
Session-list tests cover nested expansion, cold loads and retry, direct-parent
opening, mutation guards, focus preservation and revealing the current child.

`test/dsh-e2e.el` with `DSH_E2E_SUBAGENTS=1` requires a working model provider
and graphical Emacs. It creates both child modes with real delegation, uses
the real minibuffer to select them, verifies xref return and other-window
navigation, pages history, sends follow-up, stops a continuable child, and
checks disconnect/reconnect input gates. Parent disposal/reactivation remains
a deterministic synthetic-summary test rather than a timing-dependent model
scenario. The E2E cleans up its temporary chat buffers and archives its parent.
