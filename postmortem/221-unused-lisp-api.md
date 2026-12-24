# 221 — Retire unused theme and Lisp interfaces

## Background

At `a485893` the shared palette still exposed color settings whose only
consumers were unused faces. Two tests checked that old faces existed.
The token API from `df93cd5` included five single-use setters, and the
model selection result type introduced in `6af4c54` had no application
consumer. Control projection keys still exposed server naming to UI code.

## Decision

Remove the following names without aliases, following
[138](138-unused-helpers-and-modeline-overrides.md) and
[167](167-inert-surface-cleanup.md).

- For `dsh-emacs-…-face`, remove `user`, `assistant`, `tool-output`,
  `tool-running`, `tool-status`, `group-count`, `border`, `border-muted`,
  `border-tool`, `session-cwd`, `session-branch`, `session-id`,
  `session-status`, `mode-line-buffer` and `mode-line-badge`.
- For `dsh-emacs-color-…`, remove `user`, `assistant`, `border` and
  `border-muted`, including each `-dark` variant.
- Remove `dsh-emacs-set-usage-…` for `input`, `output`, `cache-read`,
  `cache-write` and `cost`, plus `dsh-emacs-subagent-token-total`
  and the `dsh-protocol-model-selection-result` struct.

Decode known control keys to symbols in the protocol module. Distinguish
the four kinds of subagent data on the decoded cell itself.

## Why

The theme audit included inheritance and dynamically selected faces.
Editing a removed color could never affect a rendered row. The cumulative
usage operation can update all five fields directly. Child details show
the four counts separately. The model picker already refreshes selection
after success. Key conversion belongs at the point where a decoder first
needs the name to interpret the value.

## Consequence

Update external Lisp and saved customizations as described in the
[0.9.0 release notes](../CHANGELOG.md). Unknown projection names remain
strings with their raw values. The server protocol is unchanged.

## Known limitations

Source reload keeps old definitions and cached cells. Restart Emacs to
apply the new key conventions throughout the process.
