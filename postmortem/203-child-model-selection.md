# 203 — Choose a model for one child

## Background

At `0fb72c8`, both pickers rejected child conversations. Host `741a7ae1a5`
can change a local continuable child's route without changing user defaults.
It records the next model separately from the one used by the last step.

## Decision

Reuse the [model and effort pickers](../docs/model-picker.md). Require a
local continuable address and an available root before prompting and again
before writing. Read the child's next choice through the passive projection
endpoint. Send the complete choice to the child-specific operation.

## Why

Changing effort immediately after changing model must keep the new model.
The existing directory and mode-line contract tracks the last model used
([141](141-live-model-selection.md)). A passive read on each child picker
invocation avoids adding a second cache for a value used only on demand.
If the Host cannot confirm persistence, the live choice may already have
changed. A read resolves the current choice without repeating a write.

## Consequence

The parent keeps its route. Legacy history and external executions gain no
controls. The [selection tests](../test/dsh-test-model-selection.el) cover
the child request, effort reuse and uncertain outcomes. See the
[0.9.0 changes](../CHANGELOG.md).

## Known limitations

The child picker needs one extra read. Already prepared steps keep their
route. A live read cannot prove that the choice will survive a Host crash.
