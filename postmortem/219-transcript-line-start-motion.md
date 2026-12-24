# 219 — Start-of-row vertical motion in chat transcripts

## Background

At `ad56c49`, `dsh-emacs-mode-map` leaves `next-line` / `previous-line`
unbound, so arrow keys and `C-p` / `C-n` run stock Emacs motion.  With
`word-wrap`, `line-move-visual` moves by display rows but preserves the goal
column: it calls `posn-at-point`, records `temporary-goal-column`, and asks
`vertical-motion` for that column on every stop.  A chat cursor normally
rests at the end of the draft in the composer, often far to the right, so
each upward move clamps to the end of a shorter reply line.  Moving from
the composer also ran the column-preserving path before any correction, and
the user reported line-end movement as slow.  The requested behavior was
line-start movement in the transcript, not a change to composer editing.

Magit remaps `next-line` / `previous-line` in its keymap
(`magit-previous-line` / `magit-next-line`), which is the right seam for a
mode-local vertical-motion policy.  Magit's own commands still delegate to
stock column-preserving motion; its section `n` / `p` commands jump to
heading starts instead.  The requested behavior here is therefore a
chat-specific line-start policy per visual row, using the same remapping
seam.

## Decision

`dsh-emacs.el` now remaps `[remap next-line]` and `[remap previous-line]`
in `dsh-emacs-mode-map` to `dsh-emacs-next-line` and
`dsh-emacs-previous-line`.  `dsh-emacs-line-move-to-line-start` (default
`t`) controls the policy; an explicit `goal-column` or a nil option delegates
to stock motion.  The commands need the input marker and boundary owned by
`dsh-emacs-input.el`; that module's editing hooks, clamps and text operations
were not changed except that `dsh-emacs--input-end`'s fallback checks the
buffer extent (`(> (point-max) (point-min))`) instead of `(not (bobp))`, so
error normalization can query it with point at the top row.

Outside the editable input, a move calls `(vertical-motion (cons 0 arg))`
directly and lands at the first character of the target visual row.  It
does not call `line-move-visual`, `posn-at-point`, or preserve a goal
column.  Wrapped continuation rows are separate stops; folded invisible rows
are skipped by the same display motion.  Every such move resets
`temporary-goal-column` and a buffer-local stock-chain flag to nil.
Boundary failures are normalized before signaling: a point below the input
is pulled to `dsh-emacs--input-end`, and a point left of the prompt on the
input line is pulled to the edit start, because post-command hooks do not
run after an error.  With the real end-of-buffer overlay, overshooting from
the transcript signals `end-of-buffer` with point at the input end rather
than on the phantom line; a two-row down from the last transcript row
clamps at the input end without an error, matching stock geometry.

Inside the editable input the command first probes the target row with the
same zero-column `vertical-motion`.  If the target row is a transcript row
above the prompt line, the move goes directly to that row's start; this is
the Up-from-draft reading path and never runs stock column-preserving
motion.  If the target row is inside the composer or below it, point is
restored and stock `next-line` / `previous-line` runs, so multi-line draft
editing keeps its column, goal memory across short rows, and stock bottom
clamping.  A `dsh-emacs--line-move-stock-p` buffer-local flag records that
the previous move used this stock path.  When it is set,
`dsh-emacs--call-stock-line-move` maps the previous wrapper symbol to its
stock counterpart in `last-command`; stock `line-move-visual` and
`line-move-1` then see a normal `next-line` / `previous-line` chain across
directions and `line-move-visual` values.  A transcript line-start move
clears the flag, so the first stock move after re-entering the draft starts
a fresh column chain from the actual point.

## Why

Goal column zero removes the right-edge landing the user reported and skips
the two measured costs of stock visual motion: `posn-at-point` for the goal
column (about 0.8 ms on the first move in a GUI 80×34 probe) and the
larger horizontal scan for a far-right goal column.  In that probe, steady
`line-move-visual` cost about 0.25–0.32 ms per row, while direct
`(vertical-motion (cons 0 arg))` cost about 0.11–0.19 ms per row; 25 real
`<up>` presses through the command loop took about 8.2 ms stock versus
4.6–6.1 ms with zero-column motion.  The gain is modest; redisplay dominates.
Post/pre-command hooks measured negligible.  The synthetic probe is not a
production benchmark.

Visual rows, not logical lines, are the unit because chat replies wrap long
paragraphs; `forward-line` would skip the wrapped middle of a reply.  A
continuation row's start is its first displayed character, which is not
buffer column zero, and `current-column` there can be large.

Keeping stock editing motion inside the composer was explicit in the
request and is necessary for multi-line drafts.  Delegating the probe target
that leaves the input avoids paying the column-preserving cost on the
Up-from-draft path.  Mapping `last-command` and tracking the stock chain
fixed real regressions found while probing: without it, mixed-direction
editing moves (`<down> <up>`) through a shorter middle row reset the goal
column to the clamped position, `line-move-visual=nil` reset it every move,
and bottom clamping lost the column.  The option and `goal-column` keep an
escape hatch to stock Emacs behavior, and `M-x next-line` / `M-x
previous-line` invoke stock commands directly (command remapping does not
apply to `execute-extended-command`), which the docs state.

Rejected alternatives: buffer-local `goal-column` zero would force logical
lines and skip wrapped rows; post-command snapping after stock motion would
still pay the line-end cost first; binding only `C-n` / `C-p` / arrows would
miss other keys using stock commands; changing input editing everywhere was
out of scope; and adding a separate `magit-section`-style heading command
would be a different feature from per-row up/down.

## Consequence

`Up` / `Down` and `C-p` / `C-n` in a chat buffer land at the start of each
target visual row by default; moving up from the draft at the right edge
walks reply rows from their starts.  Composer editing keeps stock motion,
goal memory and bottom clamping.  Default mode boundary errors leave point
at a valid row start or input boundary, not on the phantom line or prompt
icon.  `dsh-emacs-line-move-to-line-start` nil, or a non-nil `goal-column`,
restores stock behavior.  README, `docs/customization.md`,
`docs/architecture.md` and CHANGELOG document this.  New unit tests in
`test/dsh-test-navigation.el` cover remapping, line-start traversal with
prefix arguments, composer column preservation and goal memory across
options / `line-move-visual`, real welcome-header and end-overlay geometry,
and boundary normalization; the new GUI test
`dsh-emacs-gui-chat-line-move-to-line-start` covers word-wrapped
continuation rows, arrows, option nil, composer editing and goal memory in
a real display.

## Known limitations

Visual-row starts depend on window width and faces; resizing changes where
wrapped rows begin.  Tall display rows such as inline images are crossed by
display row rather than pixel-scrolled with `auto-window-vscroll`, so an
image taller than the window may be skipped in one step; chat thumbnails are
bounded to a few lines.  Stock `M-x next-line` / `M-x previous-line` and
direct Lisp calls bypass command remapping.  With the option nil or an
explicit `goal-column`, stock line-end behavior returns, including whatever
boundary handling stock provides.  Performance was checked with synthetic
buffers, not a long live session; redisplay remains the dominant cost.
