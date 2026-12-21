# 217 — Hide session ids in the switch picker

## Background

The switch picker in `dsh-emacs.el` shows a bare title for a unique session
title and appends the workspace name for same-titled sessions. When that
visible label still collided, `dsh-emacs--switch-entry-labels` appended
` · <full session id>` (`8ea50b7`). In a workspace with many sessions that
share an auto-generated title, such as `Review staged changes (dsh-emacs)`,
rows filled the screen with a 70-character `session-emacs-<sha256>` suffix.
The id was there only because the completion label doubles as the lookup
key; it is not how users recognize a conversation. The suffix also inflated
the widest label to 119 columns, pushing the new activity-time column from
53 to 125.

## Decision

`dsh-emacs--switch-entry-labels` never builds a session id into a visible
label. It computes the base label as before: the display title, or
`title (workspace)` when several candidates share a title. Collisions of
that base are tracked by occurrence count and a set of already used raw
completion strings. The first occurrence uses the base unchanged; later
ones get a generated ` [N]` suffix (`[2]`, `[3]`, ...). The raw string still
contains that suffix, so completion candidates and the label-to-id table
are distinct. The generated suffix alone is propertized with an empty
`:display` string, so Vertico, the stock completions buffer and other
display-property-aware frontends show only the base label. If a literal
title already ends in the same generated text, the loop increments until
the raw string is free while the visible base stays untouched. A first
occurrence that collides with an earlier generated raw string is handled
the same way: its visible base is kept and only a hidden suffix is added.

The label carries `dsh-emacs-switch-label-width` with the display width of
its visible base. `dsh-emacs--switch-label-width` reads that property so the
activity column is measured from what the user sees, never from hidden
characters. The id stays only in the `(LABEL . ID)` entry and its lookup
table. If a frontend strips text properties before returning the picked
string, the raw ` [N]` characters still match the id table. If a frontend
ignores display properties, the fallback is a short readable ordinal, never
a session id.

## Why

Completion frameworks identify a pick by its returned string, so two
identical raw candidates cannot select different sessions. Position-based
hooks differ between Vertico, stock completion and other frontends. Zero
width Unicode markers are font-dependent. A display-invisible generated
suffix uses the same ordinary text-property mechanism the package already
relies on for `:align-to`, survives property stripping as raw text, and
keeps candidates `equal`-distinct on every Emacs.

The suffix is hidden rather than shown as `[2]` because the session list
already shows duplicate titles as identical rows in recency order. The
activity column next to each title is the useful differentiator; an ordinal
would still add visual noise that the user asked to remove. Keeping the
first occurrence untouched and numbering only later collisions also means
the common case has no hidden text at all.

## Consequence

No switch row displays a session id. Same-title sessions from different
workspaces show their workspace: the all-workspaces picker's muted
`[workspace]` tag in its aligned post-title column (218), or the scoped
picker's appended `(workspace)` disambiguator. Collisions within that visible label look identical and stay
separately selectable in recency order, with their own relative times. In
the all-workspaces picker every base label is the bare title, so the hidden
ordinal handles collisions both across and within workspaces without a
redundant `(workspace)` in the title. The time column uses visible widths:
in the live workspace of 216 candidates, 29 rows needed hidden collision
markers, the widest visible label is 47 columns, and the shared time column
is 53 instead of 125. Existing unique/workspace labels, filtering, recency
order, the id table and selection are unchanged for all other rows.
`docs/customization.md`, CHANGELOG and postmortem
[216](216-switch-session-activity-time.md) reference the new layout.
`test/dsh-test-workspace.el` covers three identical titles with different
ids: identical visible labels, distinct hidden raw strings, no id substring,
visible width used for the time column, the `:align-to` suffix, lookup back
to every id and picking the third row returning the third session.

## Known limitations

Identical visible rows have no visible ordinal; they are told apart by
recency order and the time column. The generated ` [N]` is still part of the
raw completion string, so typing a matching `[N]` can filter to that hidden
candidate, and frontends that ignore `display` properties show the ordinal
as a fallback. Screen readers or copy tools that inspect raw buffer text
instead of the rendered glyphs may encounter it.
