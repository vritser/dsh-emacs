# 216 — Show last activity time in the session switcher

## Background

At `ad56c49`, `C-c C-s` and `C-c M-s` opened a completion picker over the
visible sessions (`8ea50b7`). Candidates were ordered by the server's
`updatedAt` (`db0d2aa`), but each row showed only a title and, for duplicate
titles, a workspace or session-id disambiguator. A row could be ranked by
activity the user could not see, and same-titled sessions gave no hint which
one was older. The session list already had a muted relative time column
backed by `dsh-emacs-session--compact-time` and positioned with an
`:align-to` display space.

## Decision

`dsh-emacs-switch-workspace-session` exposes each candidate's cached
`updatedAt` through `completion-extra-properties`: `:annotation-function`
returns the suffix for frontends that read only annotations, and
`:affixation-function` returns it as the row suffix. The suffix is one space
carrying the display property `(space :align-to COLUMN)` followed by the
muted compact time from `dsh-emacs-session--compact-time` (`now`, `5m`,
`10mo`, and so on). This is the same positioning mechanism the session list
uses. The time is display-only and never part of the candidate label.

`dsh-emacs-session.el` owns two shared display constants:
`dsh-emacs-session--title-width` (46) and `dsh-emacs-session--time-column`
(52, the title field plus its leading glyphs and two-column gap). The list
renderer keeps its existing layout through them. The picker's first metadata
column is `max(52, widest visible title + 6)` display columns, computed from
the full candidate set, not just the visible slice. The six columns reserve
up to four for a completion frontend's leading icon and the list's
two-column gap: Nerd Icons adds an arrow before every title, and in the
running GUI its prefix measures about 3.6 canonical columns. Titles wider
than the list's field widen this column for every row; they are not
truncated in the picker. Display-invisible collision markers documented in
[217](217-hide-session-ids-in-switch-picker.md) do not count toward title
width.

In the workspace-scoped picker the aligned activity time starts at that
column directly. The all-workspaces picker first shows the aligned workspace
tag column and moves the time column to
`title column + widest tag + 2`
([218](218-workspace-after-session-in-switcher.md)). Formatted times and the
columns are snapshotted when the picker opens, so the drawn value and the
column cannot disagree and neither moves as the user types or scrolls. A
session without a timestamp gets no time suffix (the workspace tag still
appears in all mode).

## Why

The first version appended the time directly after each title, so its
position depended on the title. Padding the suffix with spaces measured by
`string-width` aligned the logical column but still looked ragged in the
real GUI for CJK titles. A screenshot showed pure-ASCII rows starting their
times together while every row containing Chinese characters drifted left,
by up to about 44 pixels. The frame uses a 10-pixel Monaco cell and counts
a CJK character as two display columns, but the fallback glyph renders at
about 16 pixels rather than 20. Spaces therefore cannot place the time at a
fixed visual column. `:align-to` lets Emacs compute the stretch to an
absolute display column from the actual window position, as the session
list already does. A hidden-frame pixel probe in the running GUI through
Vertico's `vertico--display-string` and the real Nerd Icons prefix measured
a time start of 1250 pixels for titles of display widths 14, 22, 25, 47,
and 119 at column 125.

Values are left-aligned at the column like the session list. An intermediate
version right-aligned them to a common end, which lines up the ends of `5m`
and `now` but moves their starts away from the list's look. A window-relative
right edge was rejected because posframe and the minibuffer can have
different widths. Truncating long labels inside the affixation triple was
rejected because some frontends treat its first element as the completion
string and stock mouse selection can reuse it. Letting the column grow with
the widest visible label keeps every row aligned and every label selectable;
the separate session-id question is settled by
[217](217-hide-session-ids-in-switch-picker.md). If a frontend has no
leading icon there is simply more gap before the time.

## Consequence

Both switch commands show a muted relative time at one fixed pixel column
per picker, left-aligned like the session list; the all-workspaces picker
puts its aligned workspace-tag column before that time column (218).
Recency order, bounded candidate delivery, filtering and the list renderer's
output are unchanged, and the visible disambiguation no longer contains
session ids (217). The picker
stays within the entry point's switch UI; no protocol or session-state
ownership moved. README, `docs/customization.md` and CHANGELOG document the
behavior. Unit tests in `test/dsh-test-workspace.el` cover the shared
default column 52, column growth to 56 for a 50-column title, the
`:align-to` property, left-aligned two- to four-column values, omitted
timestamps, faces, affixation rows, display-only filtering and
disambiguated labels.

## Known limitations

Relative ages are a snapshot taken when the picker opens; there is no timer
that refreshes an already open picker, so reopen it to update the labels.

The shared columns follow the widest visible title and workspace tag.
Before 217 appended session ids for every collision, a live workspace of 216
candidates had a 119-column label and pushed the column to 125; with those
ids hidden the widest visible scoped title is 47 columns and the column sits
at 53, one column past the session list's default. In the live
all-workspaces picker the widest workspace tag adds 19 columns plus a
two-column gap, putting the aligned times at 74 (218). A long workspace name
can widen the time column further, and a narrow minibuffer or posframe can
clip it (and very long titles were already wider than such a frame). The
six-column allowance covers a leading icon of about four columns such as the
Nerd Icons arrow; a wider frontend gutter can make the widest title run into
the tag column, in which case Emacs never pulls text backward and the tag
simply follows that title. Frontends that ignore completion affixation and annotations, or
`display` properties on suffix text, do not get the aligned time column.
No absolute timestamp or tooltip is shown, and the granularity is the
session list's.
