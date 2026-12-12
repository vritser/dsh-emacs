# 194 — Keep trimmed human rounds reachable

## Background

`af33042` applied the transcript limit at live turn completion. At `2d3275e`
the character cut could leave a partial answer while pagination still
pointed before the discarded text. A chat that had reached the beginning
could report that no older rounds remained.

## Decision

Keep the server turn sequence on the opening user row, including a local
echo once the host confirms it. Trim paginated history at a marked row,
update the exclusive page cursor and retain the live event anchor. Keep
the latest round when no suitable cut exists.

## Why

The row moves with the transcript as older pages and deferred content land.
It gives pagination a durable sequence without a second transcript index.
A reconnect skips already consumed events, so the raw snapshot cannot
reset the visible boundary. A page request must also reach events newer
than the original snapshot when live turns have been trimmed.

## Consequence

The same history command retrieves evicted rounds. The UI can prune its
marker index after the cut, while the renderer retains unfinished operations
and questions awaiting late answers. See the [0.9.0 fixes](../CHANGELOG.md)
and [history tests](../test/dsh-test-history.el).

## Known limitations

The limit stays soft during a long round, while browsing, and when no
safe user opening is available. A buffer without a server pagination
cursor retains the character-based limit.
