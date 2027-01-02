# 253 — Show and edit workspace environments

## Background

dsh 0.4.0-rc.2 (`29eacede0b`) identifies workspaces by `workspaceId` and
moves their directory lists into environments. The `workspace/follow`
baseline now carries `environments` and each `WorkspaceView` names a
`defaultEnvironmentId`; `environment` and `environmentRemoved` increments
update those records. [252](252-workspace-identity.md) already resolved
shared main directories for new sessions and the list filter, but the
client still cached only `WorkspaceView.path` and ignored the environment
records. Multi-folder workspaces therefore looked single-folder, and there
was no client workflow for `workspace/updateEnvironment`.

## Decision

`dsh-emacs-protocol.el` decodes environment resources and environments,
adds the workspace default environment ID and list-level environment
collection, and encodes `workspace/checkResources` and complete
`workspace/updateEnvironment` replacements. `dsh-emacs-directory.el` owns
the environment cache keyed by ID. The event layer replaces it with each
baseline, applies its increments before or after a baseline, replays them
inside refresh spans, and clears it on connection cleanup.

Workspace headers with more than one resource show a compact directory
count and list every directory in `help-echo`. `I`
(`dsh-emacs-describe-workspace`) displays identities and all cached
directories in a read-only help window. `E`
(`dsh-emacs-edit-workspace-folders`) prompts for one add, remove or
make-main action and applies it immediately. Promotion keeps the former
main folder. Removing the main folder promotes the sole remaining folder
or asks which one to promote. Each edit checks `updatedAt` and submits
one complete replacement. Unknown resource kinds block editing.

## Why

Keeping environment records separate from workspace rows mirrors the Host:
an environment increment can arrive before any workspace upsert, and one
environment belongs to one workspace. A hash cache avoids repeated linear
scans and makes stale-or-orphan frames harmless. The workspace path stays
the main-directory authority because sessions start there; matching a
project against secondary folders would disagree with the Host.

The header stays one line so targeted row updates and viewport markers keep
their existing contract. Full directory text belongs in a stable help
buffer and tooltip, not in a header that may be clipped. Editing through
ordinary prompts avoids a second editable major mode and its key conflicts.
Resolving Host paths on the client could collapse two distinct folders
when the machines have different symlinks. We preserve stored paths and
leave physical path resolution to the Host. Checking every retained
directory would also prevent recovery from a missing main folder. The
Host accepts retained paths even if they are missing, so Emacs checks
only a new or newly promoted folder.

The HTTP response can arrive after a newer edit or deletion on the
workspace stream. Only the stream updates the cache. Comparing the
environment timestamp before submission catches changes already received.

## Consequence

Workspace headers now reflect multi-folder environments and expose `I` and
`E` in the session list. Existing chats keep their `default-directory` and
running tools keep their current working directory. New sessions start
in the new main folder. Older baselines without environment
metadata still render and describe the single workspace path. See the
[workspace folder documentation](../docs/customization.md#workspace-folders).

## Known limitations

Only the default environment is exposed, matching the current workspace
contract. Resources are edited as local directory paths; non-directory
kinds are read-only and block editing the rest of that environment.
Availability is a call-time snapshot. A Host-side change after the local
check but before `updateEnvironment` cannot be prevented, and the UI waits
for the next follow update before showing new folders or a new main path.
