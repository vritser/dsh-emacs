# 247 — Navigate buttons in the current chat window

## Background

At `1ea0fe8`, the [approval cycle](209-inline-tool-approvals.md) reached
pending decisions from the composer. Reaching **Continue** or **View
changes** required moving to the button manually. Once there, Emacs could
wrap to a button in a distant round.

## Decision

Keep completion on `TAB` in a nonempty draft. Use `TAB` and `Shift-TAB`
to visit visible buttons, with a separate cycle for approval decisions.
Give [Continue](246-inline-continuation.md) the first stop when available.
Highlight the whole button and keep activation on `RET`. Let `C-g` return
to the starting position. Keep navigation active after **Copy** and show
**Copied** on the button for one second.

## Why

The same chat can show different rounds in two windows. Reading the
selected window's button properties on each keypress follows scrolling,
folds and live replacements without storing a second list of actions.
Remapping the standard button commands in chat mode lets approval buttons
use the same keymap as other text buttons.

A marker follows the starting position when new output shifts the draft.
Window-specific overlays keep the highlight and copy confirmation local
to the reader. Replacing the underlying text would also move nearby
buttons and change what a reader can search or copy from the transcript.

## Consequence

Readers can stay in an older round while using **Copy** and **Fork**.
The draft is a stop when its end is visible. `C-c >` still returns to it
from anywhere. See the [changelog](../CHANGELOG.md).

## Known limitations

Navigation covers transcript text buttons. Disclosure titles and inline
controls implemented with their own keymaps keep their existing bindings.
