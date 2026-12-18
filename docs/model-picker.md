# Model Picker

Both model and effort pickers use the deployment catalog in dsh
0.3.0-rc.4. In a local continuable subagent chat with an available
root, `C-c C-m` and `C-c C-e` affect only that child. They read its next
choice from `session/projections` and call
[`subagents/selectModelByUser`](rpc.md#414-subagent-controls). An already
prepared step keeps its model. A write with unconfirmed persistence triggers
a fresh read. The client never resubmits the write automatically.

In an ordinary chat, `C-c C-m` (`dsh-emacs-select-model`) reads the model catalog
(`models/catalog`, session-agnostic, args `{}`) and calls
`session/selectModel`. Rows show the model **id** only (the provider name lives
inside the row key, so it stays searchable while filtering); duplicates of the
same id across providers keep their provider visible in the suffix.

- **Reference model**: the catalog's `default` selection (host default) is
  folded into the picker's "current" reference; the session's actual
  last-used model rides the `modelSelection` projection (list rows / follow &
  control projection frames) and is what the mode-line model segment shows.
  The prompt shows the running selection as **`provider/model`**, where
  `provider` is the same display name used for the group headers (so the
  prompt and the list agree), e.g.
  `Select model (current DeepSeek/deepseek-v4-flash-0731):`; an empty
  reader result keeps it. A frontend may accept its highlighted row on RET
  from an empty minibuffer.
- **Sticky provider groups**: the table carries a `group-function` in its
  completion metadata. Modern vertico (and Emacs 27+ `*Completions*` buffers)
  draw one sticky header per provider, recomputed on every filter input, so
  grouping is never lost while searching — no `vertico-group.el`/group-mode
  needed. In completion UIs without group support, provider headers are
  ordinary candidates and colliding ids fall back to a per-row provider suffix.
- **Header style**: inside the picker, `vertico-group-format` is overridden
  buffer-locally by `dsh-emacs-model-group-format` (defaults to just the
  provider name — vertico's stock long separator lines are dropped; other
  completions keep their global format unchanged).
- **Row icons**: the table metadata declares its own `category`
  (`dsh-model`), which keeps row prefixes clean against
  `nerd-icons-completion` by default. Once that package is loaded, the picker
  auto-registers a default chip icon (`nf-cod-chip`) for the category — zero
  configuration. To use a different icon, register the category yourself and
  your entry wins (the auto default is skipped):
  `(add-to-list 'nerd-icons-completion-category-icons '(dsh-model . (nerd-icons-faicon "nf-fa-robot" nerd-icons-blue)))`
- **Reasoning effort**: models that declare `reasoning` options (efforts +
  defaultEffort) get a second mini-prompt right after the model pick.
  Re-picking the current model pre-selects its live `reasoningEffort`; other
  models pre-select their `defaultEffort`. The chosen id is sent as
  `reasoningEffort`. Models without `reasoning` send no
  effort field at all.
- **Standalone effort switch** (`C-c C-e`, `dsh-emacs-select-effort`): reads
  the same catalog and keeps the provider and model. Ordinary sessions can
  fall back to the catalog default. Child chats require a known child choice.
  The picker preselects the current effort. A model without `reasoning`
  options reports that and sends nothing.
- **Behaviour**: an empty string returned by the reader keeps the current model
  (no RPC). A completion frontend may accept its highlighted row on RET from an
  empty minibuffer instead, so that case selects the highlighted model; unknown
  input is rejected, `C-g` cancels cleanly inside the RPC filter. When Vertico
  is active the picker locally disables extra sorting and pre-selects the first
  row.
