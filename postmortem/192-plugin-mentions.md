# 192 — Plugin mentions in the @ menu

## Background

The `@` menu carried two reference kinds: workspace files/directories from
`fileReferences/list` and cross-session references from
`sessionReferenceResolver/candidates`. A later dsh alpha (host commit
`90ec88f48b`) added a third kind: a client may send the canonical
`@[title](dsh-plugin:package-name)` mention for any installed plugin, and the
host's `agent/pre-step` listener appends a bounded plugin metadata message
before the model step. This is not Web-only logic —
`pluginManager/listBundles` exposes the installed packages (name, version,
`installed`, localized `meta.title`) to every client. This record covers the
Emacs composer side.

## Decision

`dsh-emacs-reference.el` adds `pluginManager/listBundles` as a third
asynchronous candidate source. The parameter-less reply is filtered in the
client to `installed: true` bundles whose package name or localized title
matches the typed query. Rows show `@title`, a pick keeps that short title in
the buffer, and the canonical `@[title](dsh-plugin:name)` text hangs off the
same `dsh-emacs-reference-canonical` chip property used for sessions, so
sending expands it exactly like the Web composer. Transcribed plugin mentions
collapse to `@title`; they are display-only because dsh-emacs has no local
plugin view.

## Why

The host already owns mention parsing and metadata injection, so the client
only needs the same composer contract as files and sessions. Reusing the
existing atomic chip, send-time expansion and rendering rules kept the change
to one module and avoided a plugin-specific transport, approval flow or stream
support. A separate plugin RPC or a Web-only composer dependency would have
split the reference grammar across clients for no gain.

The client-side title filter is necessary because `listBundles` has no query
argument; it uses the same ordered-character matching as the stale-cache path,
so a plugin row never appears without matching the typed token.

## Consequence

The combined menu order is files, directories, sessions, then plugins.
`dsh-emacs-reference-max-plugins` caps only the plugin group. Installed
bundle titles share the row-uniqueness pool with session labels and file
paths. Plugin mentions are not jump targets; RET/mouse-1 remains a session or
file action only. While adding the title-escaping test, the existing label
unescaper was found to pass `literal` to `replace-regexp-in-string`, so `\]`
and `\\` in session labels were never decoded; it now expands the group
reference and both mention kinds collapse correctly.

## Known limitations

`listBundles` is fetched once per settled reference query even though its
reply does not depend on the query, because plugin matching is client-side and
the slice follows the shared fetch generation. A plugin is offered only when
the profile declares it (`installed: true`); installation-shipped bundles
that are not selected are not listed. There is no local plugin detail view, so
a plugin chip is intentionally not clickable.
