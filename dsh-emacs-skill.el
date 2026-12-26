;;; dsh-emacs-skill.el --- Skill catalog (skills/list) and /name gestures -*- lexical-binding: t; -*-

;; Copyright (C) 2025 vritser

;; Author: vritser
;; Version: 0.9.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; dsh skills are host-side instruction bundles (a SKILL.md plus optional
;; resources) that a Session sees through its cwd + agent-preset composition.
;; The `skills' namespace has exactly one endpoint — `skills/list' (typert
;; Remote, HTTP path /api/skills/list, args {request: {sessionId}}, value
;; {skills: SkillEntry[]}) — and this file provides:
;;
;;   - `dsh-emacs-skill-catalog'         per-session cached catalog (read)
;;   - `dsh-emacs-skill-catalog-fetch' / `dsh-emacs-skill-catalog-sync'
;;                                       async / sync fetch and cache
;;   - `dsh-emacs-skill-catalog-invalidate' / `...-catalog-refresh'
;;                                       drop and re-fetch the cache
;;   - `dsh-emacs-skill-prefetch'        warm the cache when a session opens
;;   - `dsh-emacs-skill-label'           the description as shown in the "/"
;;                                       list (user-only skills marked)
;;   - `dsh-emacs-skill-open'            open the picked skill's SKILL.md
;;
;; Skills have no menu of their own: they share the "/" surface with the
;; command registry, so `dsh-emacs-command' in dsh-emacs-command.el lists both
;; catalogs and inserts the "/name " gesture when a skill is picked.
;;
;; **Invoking a skill has no wire of its own.**  It is an ordinary prompt
;; whose text carries a `/name' gesture wherever a word can start; the host's
;; skill tool scans the direct user input for that gesture and injects the
;; skill body as a user message before the next step.  A user-only skill (no
;; `modelInvocable') is just as invocable — it only cannot be loaded through
;; the model-facing `skill' tool.  So the client never calls a "run skill"
;; RPC: the "/" completion and the slash menu in `dsh-emacs-command.el'
;; (which merge this catalog into the command candidates) only help name the
;; gesture, and the existing send path (`dsh-emacs--submit-prompt') delivers
;; it.  A `/name' line is first offered to `commands.execute'; a
;; skill name is not a registered command, so the host declines it and the
;; admission-miss fallback sends the line as an ordinary prompt — the same end
;; state as dsh web, which routes a skill pick straight into the composer.
;;
;; The catalog is a cold read of the session's current composition, so
;; switching the agent preset can change it; `dsh-emacs-skill-catalog-refresh'
;; re-reads it on demand.

;;; Code:

(require 'dsh-emacs-catalog)
(require 'dsh-emacs-protocol)
(require 'dsh-emacs-ui)

(defgroup dsh-emacs-skill nil
  "Skill catalog (skills/list) and its /name gestures."
  :group 'dsh-emacs)

(defcustom dsh-emacs-skill-prefetch t
  "Whether opening a session pre-fetches its `skills/list' catalog.
The fetch runs on a short timer after the chat buffer opens, so the
catalog is already cached by the time the first \"/\" or TAB is typed
— no synchronous round trip on the first completion.  The prefetch is
a no-op when the catalog has already been fetched."
  :type 'boolean
  :group 'dsh-emacs-skill)

(defcustom dsh-emacs-skill-prefetch-delay 0.5
  "Delay (seconds) before the `skills/list' pre-fetch runs.
Keeps the prefetch from racing the session-history load that also
starts when the chat buffer opens.  A plain timer is used (not an idle
one), so the catalog still lands while a reply streams — an idle timer
would be starved by the pending event-stream output."
  :type 'number
  :group 'dsh-emacs-skill)

;; ---------------------------------------------------------------------------
;; Catalog (skills/list)
;; ---------------------------------------------------------------------------

(defun dsh-emacs-skill-catalog (&optional session-id)
  "Return cached skills for SESSION-ID, defaulting to the active session."
  (dsh-emacs-catalog--get 'skills session-id))

(defun dsh-emacs-skill-catalog-invalidate (session-id)
  "Forget SESSION-ID's skills and discard replies to outstanding reads."
  (dsh-emacs-catalog--invalidate 'skills session-id))

(defun dsh-emacs-skill-catalog-fetch (session-id &optional callback)
  "Fetch SESSION-ID's skills asynchronously unless a read is in flight.
CALLBACK receives the items, or nil on failure or an empty result.
Superseded reads never update the cache or notify CALLBACK."
  (dsh-emacs-catalog--fetch 'skills session-id 'async callback))

(defun dsh-emacs-skill-catalog-sync (session-id)
  "Return cached skills for SESSION-ID, reading synchronously on a miss.
An empty result is cached.  Failure returns nil and reports a message."
  (dsh-emacs-catalog--fetch 'skills session-id 'sync))

(defun dsh-emacs-skill-prefetch (session-id)
  "Schedule a skills read for SESSION-ID when enabled and still needed.
Return the timer, or nil if the catalog is cached, busy or disabled."
  (when dsh-emacs-skill-prefetch
    (dsh-emacs-catalog--prefetch 'skills session-id
                                 dsh-emacs-skill-prefetch-delay)))

(defun dsh-emacs-skill-catalog-refresh (&optional session-id)
  "Refresh skills for SESSION-ID or the active session after a preset change."
  (interactive)
  (dsh-emacs-catalog--refresh 'skills session-id "Skill"))

;; ---------------------------------------------------------------------------
;; Presentation and file access
;; The picker itself lives with the "/" surface in dsh-emacs-command.el: one
;; menu lists the command and skill catalogs and acts by item type.
;; ---------------------------------------------------------------------------

(defun dsh-emacs-skill-label (skill)
  "Return the display label of SKILL: its description, marked when user-only.
A skill without `modelInvocable' cannot be loaded by the model through
the `skill' tool, but the user may still invoke it — so wherever skills
are listed (the \"/\" completion and the slash menu) the row says so,
the same wording dsh web uses."
  (let ((description (or (dsh-protocol-skill-description skill) "")))
    (if (dsh-protocol-skill-model-invocable skill)
        description
      (format "user-only · %s" description))))

(defun dsh-emacs-skill-open (skill)
  "Open SKILL's `SKILL.md' file, or report that the provider ships none.
SKILL is a `dsh-protocol-skill'; its PATH comes from the host (dsh
0.1.6+) and is absent for providers that manage their own resources."
  (let ((path (dsh-protocol-skill-path skill)))
    (if path
        (dsh-emacs-ui-navigate (point-marker) #'find-file path)
      (user-error "Skill /%s has no SKILL.md path"
                  (dsh-protocol-skill-name skill)))))

(provide 'dsh-emacs-skill)

;;; dsh-emacs-skill.el ends here
