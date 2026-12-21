;;; dsh-emacs-team.el --- Agent teamwork mode, mirror and save guard -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026 vritser

;; Author: vritser
;; Version: 0.8.0
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:

;; Agent teamwork is a root-session mode backed by the host's agentTeams
;; Remote namespace.  Its `agentTeam' session projection carries the saved
;; selection and shared tasks; descendants inherit the live root selection,
;; and teammates coordinate through host-side tools.  The host's task tools
;; and web UI inspect and mutate tasks; Emacs shows the mode and live task
;; counts only.
;;
;; This module owns the client surface:
;;
;;   - `dsh-emacs-team-apply' installs the decoded projection in a chat and
;;     refreshes its mode-line badge;
;;   - `dsh-emacs-toggle-agent-team' toggles the mode through
;;     `agentTeams/setEnabled' and waits for the projection to confirm it.

;;; Code:

(require 'dsh-emacs-protocol)
(require 'dsh-emacs-server)
(require 'dsh-emacs-modeline)

(declare-function dsh-emacs-subagent--child-p "dsh-emacs-subagent" ())

(defvar dsh-emacs--buffer-session)

(defvar-local dsh-emacs-team--projection nil
  "Latest decoded `agentTeam' projection for this chat, or nil when unknown.")

(defvar-local dsh-emacs-team--saving nil
  "Non-nil while this chat's Agent teamwork selection is being saved.")

(defvar-local dsh-emacs-team--saving-target nil
  "Requested Agent teamwork state awaiting host projection confirmation.")

(defvar-local dsh-emacs-team--saving-acknowledged nil
  "Non-nil after the save RPC succeeds and a projection is awaited.")

(defvar-local dsh-emacs-team--saving-diverged nil
  "Non-nil when a projection during an unacknowledged save differed from
the requested target.")

(defun dsh-emacs-team--clear-saving ()
  "Clear this chat's Agent teamwork save guard."
  (setq dsh-emacs-team--saving nil
        dsh-emacs-team--saving-target nil
        dsh-emacs-team--saving-acknowledged nil
        dsh-emacs-team--saving-diverged nil))

(defun dsh-emacs-team--report-state (projection)
  "Echo the Agent Team state shown by PROJECTION, or stay silent when nil."
  (when projection
    (message "Agent teamwork %s"
             (if (dsh-protocol-team-projection-enabled projection)
                 "enabled" "disabled"))))

;;; ---------------------------------------------------------------------------
;;; State and mode-line badge
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-team-apply (projection)
  "Install decoded Agent Team PROJECTION in the current chat.
Refresh the mode-line badge.  The host projection is authoritative;
PROJECTION nil clears the known state.  A projection arriving after an
acknowledged save releases the save guard and reports the shown state,
even when it differs from the requested target."
  (setq dsh-emacs-team--projection projection)
  (dsh-emacs-modeline-update)
  (cond
   ((and dsh-emacs-team--saving dsh-emacs-team--saving-acknowledged)
    (dsh-emacs-team--clear-saving)
    (dsh-emacs-team--report-state projection))
   ((and dsh-emacs-team--saving
         (or (null projection)
             (not (eq dsh-emacs-team--saving-target
                      (dsh-protocol-team-projection-enabled projection)))))
    (setq dsh-emacs-team--saving-diverged t))))

;;; ---------------------------------------------------------------------------
;;; Mode toggle
;;; ---------------------------------------------------------------------------

(defun dsh-emacs-toggle-agent-team ()
  "Enable or disable Agent teamwork for the current root session.
The choice is saved by the host from the `agentTeam' projection.  It takes
effect on subsequent model steps; turning it off keeps shared tasks and
teammates.  Only the root conversation can change the mode.  A failed save
is reported as unconfirmed; the host projection still decides what is shown."
  (interactive)
  (unless (derived-mode-p 'dsh-emacs-mode)
    (user-error "Agent teamwork requires a chat buffer"))
  (when (dsh-emacs-subagent--child-p)
    (user-error "Change Agent teamwork from the root session"))
  (unless dsh-emacs-team--projection
    (user-error "Agent teamwork state is not loaded yet"))
  (when dsh-emacs-team--saving
    (user-error "Agent teamwork change is still being saved"))
  (let* ((chat (current-buffer))
         (session-id dsh-emacs--buffer-session)
         (enabled (not (dsh-protocol-team-projection-enabled
                        dsh-emacs-team--projection))))
    (unless session-id
      (user-error "No session is open"))
    (dsh-emacs-team--clear-saving)
    (setq dsh-emacs-team--saving t
          dsh-emacs-team--saving-target enabled)
    (dsh-emacs--rpc-async
     "agentTeams/setEnabled"
     (dsh-protocol-agent-team-set-enabled-request session-id enabled)
     (lambda (ok value)
       (when (buffer-live-p chat)
         (with-current-buffer chat
           (if ok
               (cond
                ((and dsh-emacs-team--projection
                      (eq enabled
                          (dsh-protocol-team-projection-enabled
                           dsh-emacs-team--projection)))
                 (dsh-emacs-team--clear-saving)
                 (dsh-emacs-team--report-state dsh-emacs-team--projection))
                ;; A live projection already contradicted the target while
                ;; the RPC was in flight; waiting for the target would wedge
                ;; the guard on a state the host may never publish.
                (dsh-emacs-team--saving-diverged
                 (dsh-emacs-team--clear-saving)
                 (dsh-emacs-team--report-state dsh-emacs-team--projection))
                (t
                 (setq dsh-emacs-team--saving-acknowledged t)))
             ;; The host may have appended the selection before persistence
             ;; failed, so report an unconfirmed save rather than an undone
             ;; change; the next projection remains authoritative.
             (dsh-emacs-team--clear-saving)
             (message "Could not confirm Agent teamwork was saved: %s"
                      (dsh-emacs-rpc-error-text value)))))))))

(provide 'dsh-emacs-team)

;;; dsh-emacs-team.el ends here
