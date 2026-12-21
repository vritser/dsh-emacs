# 218 — Show workspace tags after titles in the all-workspaces switcher

## Background

`C-c C-s` (`dsh-emacs-switch-workspace-session`) switches inside the current
workspace, while `C-c M-s` (`dsh-emacs-switch-session`) lists every visible
session across workspaces. The all-workspaces picker showed bare titles for
unique titles and appended `(workspace)` only to same-titled sessions
(`8ea50b7`), then appended the full session id on further collisions until
[217](217-hide-session-ids-in-switch-picker.md) hid those ids. In a list that
crosses workspaces, an ordinary row therefore gave no clue which project it
belonged to; only ambiguous titles carried workspace text. The user asked to
add workspace display for the all-workspaces switcher and referred to it as
`C-c M-l`, which was not bound in the chat keymap.

## Decision

`dsh-emacs-switch-workspace-session` passes its prefix argument `ALL` to
`dsh-emacs--switch-entry-labels` as the new optional SHOW-WORKSPACE flag.
When non-nil, the base completion label is always the bare display title:
the workspace is not appended as a `(workspace)` disambiguator. Raw label
uniqueness still comes from the hidden ordinal suffix added in 217, now
covering collisions both across and within workspaces. With the flag nil
(workspace-scoped `C-c C-s`) the previous behavior is unchanged.

The picker builds a display-only `workspace-tag` closure after its
label-to-id table exists. For each candidate label it resolves the id, then
the workspace id through the existing session-to-workspace index, then the
workspace label through the existing memoized label resolver; ungrouped
sessions get `Ungrouped`. It returns `[name]` propertized with
`dsh-emacs-muted-face`. The layout has two shared fixed columns in addition
to the title. `title-column` is `max(52, widest visible title + 6)`, the
same formula the scoped picker uses for its time column; the six columns
leave room for a completion frontend's leading icon (Nerd Icons adds an
arrow before the title) and the two-column gap. In all mode the tag starts
at `title-column`, left-aligned. The widest tag measures
`workspace-width`; `time-column` is `title-column + workspace-width + 2`,
leaving a two-column gap after the widest tag. Scoped mode has no tag
column and its time stays at `title-column`.

The `:affixation-function` returns an empty prefix and a suffix made of an
`:align-to title-column` space, the muted tag, then the existing activity
suffix whose own `:align-to time-column` space precedes the time. A row
without a timestamp still gets the aligned tag. Nerd Icons wraps the
affixation function and prepends its arrow to the empty prefix, so Vertico
shows `arrow Review staged changes [dsh-emacs] ... 1m` with both metadata
columns placed by Emacs; stock completion shows the same row without the
arrow. `:annotation-function` returns the same combined tag-and-time string,
so frontends using only annotations also show both.

The tag is not part of the raw completion label, so workspace names do not
filter the candidates and the label-to-id table stays unchanged. The column
widths use `string-width` on visible text only:
`dsh-emacs--switch-label-width` excludes hidden ordinal suffixes and the
tag's own width is measured separately. Both `:align-to` spaces let Emacs
place the next column from actual rendered position, so wide CJK titles or
workspace names cannot drift the tags or times sideways.


`C-c M-l` is added to `dsh-emacs-mode-map` as an alias for
`dsh-emacs-switch-session`; `C-c M-s` and the prefix argument on `C-c C-s`
remain unchanged. README and customization docs list the alias.

## Why

Workspace is essential context when the picker spans projects. The first
implementation of this change put `[workspace]` in front of the title, like
the session list's Recents rows. The user suggested putting it after the
session instead. That reads better here: the session title stays the first
thing after the picker's arrow and selection highlight, the workspace is
secondary metadata next to it, and the row still ends with the relative
time. The user then asked whether the workspace tag should also be fixed
aligned. Letting it sit immediately after each title made its start depend
on the title's rendered width, the same ragged-column problem the activity
time had earlier. Giving tags their own left-aligned `:align-to` column and
moving the time to a second fixed column turns the picker into a readable
title/workspace/time table without giving up the after-title placement.
The muted tag does not compete with the title.

Right-aligning the workspace tags to a common right edge was rejected for
the same reason right-aligned times were: the session list's metadata
columns are left-aligned, and a column of names of different lengths is
easier to scan from a common start. Putting the workspace into the raw
label would make orderless or other styles match workspace text and would
reintroduce the redundant visible `[dsh-emacs] Review staged changes
(dsh-emacs)` form for duplicate titles. The hidden ordinal mechanism from
217 already decouples visible text from raw uniqueness, so all-mode base
labels can be pure titles. The scoped picker stays title-only because every
row already belongs to the workspace named in its prompt. The alias was
added rather than leaving `C-c M-l` unbound, so the shortcut the user named
reaches the changed picker.

A display-only suffix keeps the previous filtering contract: workspace
names never narrow the list. Putting the workspace into the raw label would
make orderless or other styles match workspace text and would reintroduce
the redundant visible `[dsh-emacs] Review staged changes (dsh-emacs)` form
for duplicate titles. The hidden ordinal mechanism from 217 already
decouples visible text from raw uniqueness, so all-mode base labels can be
pure titles. The scoped picker stays title-only because every row already
belongs to the workspace named in its prompt. The alias was added rather
than leaving `C-c M-l` unbound, so the shortcut the user named reaches the
changed picker.

## Consequence

The all-workspaces picker shows three fixed columns: `Title`, then a muted
`[workspace]` or `[Ungrouped]` tag, then the relative time. Tags start
together at `title-column` and times start together at `time-column`. In
the live data the widest visible title was 47 columns, so `title-column` is
53; the widest workspace label was `dsh-routing-suite` at 17 columns, making
the tag 19 columns wide and `time-column` 74. The leading completion icon
still precedes the title. Workspace-scoped switching keeps its previous raw
labels, workspace disambiguation and title-only layout with its time at 53.
Duplicate rows in all mode show the same clean tagged title in recency order
and remain separately selectable; session ids stay hidden. `C-c M-s` and
`C-c M-l` both run `dsh-emacs-switch-session`. README,
`docs/customization.md`, CHANGELOG and postmortem 216 reference the layout.
Unit tests in `test/dsh-test-workspace.el` cover the muted workspace and
Ungrouped tags after titles, their separate `:align-to` columns, bare raw
titles, hidden collision ordinals, workspace text not filtering, empty
affixation prefixes, widening of both columns for a long workspace name, and
both keybindings. A batch run through the installed Vertico, Marginalia and
Nerd Icons packages rendered rows such as
`Review staged changes [dsh-emacs] ... 1m` and
`Loose thread [Ungrouped] ... 10m` with hidden `[2]`.

## Known limitations

The tag is display-only, so typing a workspace name does not filter the
picker. Tags are left-aligned, so their right edges vary with the workspace
name's length; the time column is what lines up after the widest tag. A long
workspace name widens the time column for every row, as a long title already
widened the title column. Frontends that ignore `:affixation-function` and
`:annotation-function` do not get the workspace tag; the stock completions
buffer and Vertico use affixation. Scoped switching still appends
`(workspace)` to duplicate titles as before.
