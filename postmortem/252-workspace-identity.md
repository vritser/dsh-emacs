# 252 — Choose a workspace by identity

## Background

At `43653c6`, project navigation and session creation took the first
workspace matching a canonical path. The filter used the first matching
title. With dsh 0.4.0-rc.2 (`29eacede0b`), several workspaces can share
both. Reordering the list could change the destination of a new session.

## Decision

Resolve the project against the live workspace list. Use a unique match
automatically. For several matches, keep the [draft](111-asynchronous-session-drafts.md)
editable and let the user choose with `C-c C-c`. Keep the chosen ID across
retries. The workspace filter and the draft show IDs beside duplicate names.

## Why

On a cold start, `workspace/create` can return the first existing workspace
without revealing the other matches. Waiting for the baseline prevents this
shortcut from choosing a destination. The draft owns the core connection
during the wait. Only an explicit draft command may open the minibuffer,
as the user may be editing elsewhere when readiness completes.

## Consequence

This supersedes path uniqueness in [006](006-new-session-project-workspace.md)
and the first-match jump in [089](089-project-workspace-entry.md). Existing
workspace and chat context still take precedence. An ambiguous project
leaves the session list's normal navigation in effect.

## Known limitations

The registry can change between selection and creation. The request uses
the selected ID even after a reorder. A server rejection leaves the draft
available. A baseline timeout also preserves the text for retry.
