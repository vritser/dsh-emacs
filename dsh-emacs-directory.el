;;; dsh-emacs-directory.el --- Cached sessions and workspaces -*- lexical-binding: t; -*-

;; Copyright (C) 2025-2026
;; Author: dsh-emacs contributors
;; Version: 0.9.1
;; License: GPL-3.0-or-later
;; Package-Requires: ((emacs "28.1"))

;;; Commentary:
;; Shared session rows, identity index and workspace membership.  Snapshot
;; and live updates use the same index independently of list or chat buffers.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'dsh-emacs-protocol)

(defvar dsh-emacs--sessions nil
  "Cache of the session list.
Nil until the first `session/list' read; the list stays the only
non-nil value, so readers may iterate it directly.  Update the list through
`dsh-emacs--sessions-install'/`-add'/`-remove'/`-promote'; callers may bind
or replace it wholesale, and in-place mutation is unsupported.  Read rows
through `dsh-emacs--sessions-index' or `dsh-emacs--chat-session-item'.")

(defvar dsh-emacs--sessions-by-id (make-hash-table :test 'equal)
  "Derived index of `dsh-emacs--sessions' by session id.
Do not read it directly; `dsh-emacs--sessions-index' returns this table
and rebuilds it lazily when `dsh-emacs--sessions' was rebound.")

(defvar dsh-emacs--sessions-by-id-state nil
  "Validation stamp of `dsh-emacs--sessions-by-id'.
A list (SESSIONS HEAD TABLE) recording the list object, its first row,
and the index table that cache state describes.")

(defvar dsh-emacs--workspaces nil
  "Cache of the workspace list.")

(defvar dsh-emacs--environments (make-hash-table :test 'equal)
  "Environment ID → decoded `dsh-protocol-environment' for workspaces.
Rebuilt from each `workspace/follow' baseline and updated by environment
increments.  Missing or unknown IDs are normal while streams reconnect.")

(defvar dsh-emacs--archived-sessions nil
  "Set of archived session IDs (hash table).")

(defvar dsh-emacs--pinned-sessions nil
  "Session ID to pin rank, starting at zero for the most recent pin.")

(defvar dsh-emacs--subagent-summary-request nil
  "Live changes during one parent availability read, keyed by session ID.
The table itself identifies the request.  A full summary or removal
supersedes both fields, even if a later status changes only running.")

(defun dsh-emacs--sessions-reindex ()
  "Rebuild `dsh-emacs--sessions-by-id' from `dsh-emacs--sessions'."
  (unless (hash-table-p dsh-emacs--sessions-by-id)
    (setq dsh-emacs--sessions-by-id (make-hash-table :test 'equal)))
  (let ((table dsh-emacs--sessions-by-id))
    (clrhash table)
    (dolist (session dsh-emacs--sessions)
      (puthash (dsh-protocol-session-session-id session) session table))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions (car-safe dsh-emacs--sessions) table))))

(defun dsh-emacs--sessions-index ()
  "Return the persistent session-id → session struct hash table.
It indexes `dsh-emacs--sessions' and rebuilds lazily when the list was
replaced or its head swapped directly.  Production mutations go through
`dsh-emacs--sessions-install', `dsh-emacs--sessions-add',
`dsh-emacs--sessions-remove' and `dsh-emacs--sessions-promote', so the
index stays current without rescanning.  Rebindings through `let' or
`setq' are noticed by the list identity check on the next lookup."
  (let ((state dsh-emacs--sessions-by-id-state))
    (unless (and (consp state)
                 (eq dsh-emacs--sessions (nth 0 state))
                 (eq (car-safe dsh-emacs--sessions) (nth 1 state))
                 (eq dsh-emacs--sessions-by-id (nth 2 state)))
      (dsh-emacs--sessions-reindex)))
  dsh-emacs--sessions-by-id)

(defun dsh-emacs--sessions-install (sessions)
  "Replace `dsh-emacs--sessions' with SESSIONS and rebuild its index."
  (setq dsh-emacs--sessions sessions)
  (dsh-emacs--sessions-reindex))

(defun dsh-emacs--sessions-add (session)
  "Insert SESSION at the front of `dsh-emacs--sessions' and its index."
  (let* ((index (dsh-emacs--sessions-index))
         (id (dsh-protocol-session-session-id session)))
    (puthash id session index)
    (setq dsh-emacs--sessions (cons session dsh-emacs--sessions))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions session index))))

(defun dsh-emacs--sessions-remove (session-id)
  "Forget SESSION-ID's directory row and index entry."
  (let ((index (dsh-emacs--sessions-index)))
    (setq dsh-emacs--sessions
          (cl-remove session-id dsh-emacs--sessions
                     :key #'dsh-protocol-session-session-id :test #'equal))
    (remhash session-id index)
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions (car-safe dsh-emacs--sessions) index))))

(defun dsh-emacs--sessions-promote (session)
  "Move SESSION to the front of `dsh-emacs--sessions' and its index."
  (let* ((index (dsh-emacs--sessions-index))
         (id (dsh-protocol-session-session-id session)))
    (puthash id session index)
    (setq dsh-emacs--sessions
          (cons session (delq session dsh-emacs--sessions)))
    (setq dsh-emacs--sessions-by-id-state
          (list dsh-emacs--sessions session index))))

(defun dsh-emacs--workspaces-by-session ()
  "Hash table session-id → owning workspace-id for `dsh-emacs--workspaces'."
  (let ((index (make-hash-table :test 'equal
                                :size (length dsh-emacs--sessions))))
    (dolist (ws dsh-emacs--workspaces)
      (let ((ws-id (dsh-protocol-workspace-workspace-id ws)))
        (dolist (sid (dsh-protocol-workspace-session-ids ws))
          (puthash sid ws-id index))))
    index))

(defun dsh-emacs--apply-session-list (value &optional changes)
  "Install a full directory from VALUE or merge a parent availability read.
CHANGES records live updates since the parent read started.  Preserve
projection fields, newer status and removals.  A full directory supersedes
any older parent read, including rows absent from the new directory."
  (let ((rows (dsh-protocol-session-list--from-alist value)))
    (if (not changes)
        (progn
          (dsh-emacs--sessions-install rows)
          (setq dsh-emacs--subagent-summary-request nil))
      (let ((index (dsh-emacs--sessions-index)))
        (dolist (row rows)
          (let* ((id (dsh-protocol-session-session-id row))
                 (change (gethash id changes))
                 (item (gethash id index)))
            (cond
             ((or (null id) (eq change 'replaced)))
             (item
              (unless (eq change 'status)
                (setf (dsh-protocol-session-running item)
                      (dsh-protocol-session-running row)))
              (setf (dsh-protocol-session-agent-available item)
                    (dsh-protocol-session-agent-available row)))
             ((null change)
              (dsh-emacs--sessions-add row)))))))))

(defun dsh-emacs-session--display-title (session)
  "Use SESSION's summary title, falling back to its directory name."
  (let ((title (dsh-protocol-session-title-value session))
        (cwd (dsh-protocol-session-cwd session)))
    (cond
     ((dsh-protocol-session-blank session) "New Session")
     ((and title (not (string-empty-p title))) title)
     ((and cwd (not (string-empty-p cwd)))
      (file-name-nondirectory (directory-file-name cwd)))
     (t "Untitled"))))

(defun dsh-emacs--chat-session-item (session-id)
  "Return the cached session item for SESSION-ID, or nil."
  (gethash session-id (dsh-emacs--sessions-index)))

(defun dsh-emacs--chat-title (session-id)
  "Display title for SESSION-ID, identical to the session list row, or nil."
  (let ((item (dsh-emacs--chat-session-item session-id)))
    (and item (dsh-emacs-session--display-title item))))

(defun dsh-emacs--install-environments (environments)
  "Replace the environment cache with decoded ENVIRONMENTS."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (environment environments)
      (when-let* ((id (dsh-protocol-environment-environment-id environment)))
        (puthash id environment table)))
    (setq dsh-emacs--environments table)))

(defun dsh-emacs--upsert-environment (environment)
  "Insert or replace ENVIRONMENT in the environment cache.
An upsert before the first workspace baseline is valid and retained."
  (when-let* ((id (dsh-protocol-environment-environment-id environment)))
    (unless (hash-table-p dsh-emacs--environments)
      (setq dsh-emacs--environments (make-hash-table :test 'equal)))
    (puthash id environment dsh-emacs--environments)))

(defun dsh-emacs--remove-environment (environment-id)
  "Remove ENVIRONMENT-ID from the environment cache, if present."
  (when (hash-table-p dsh-emacs--environments)
    (remhash environment-id dsh-emacs--environments)))

(defun dsh-emacs--environment-by-id (environment-id)
  "Return the cached environment struct with ENVIRONMENT-ID, or nil."
  (when (and environment-id (hash-table-p dsh-emacs--environments))
    (gethash environment-id dsh-emacs--environments)))

(defun dsh-emacs--workspace-environment (workspace)
  "Return WORKSPACE's cached default environment, or nil.
Older fixtures or snapshots without environment metadata return nil."
  (when workspace
    (dsh-emacs--environment-by-id
     (dsh-protocol-workspace-default-environment-id workspace))))

(defun dsh-emacs--workspace-by-id (workspace-id)
  "Return the cached workspace struct with WORKSPACE-ID, or nil."
  (cl-find workspace-id dsh-emacs--workspaces
           :test #'equal :key #'dsh-protocol-workspace-workspace-id))

(defun dsh-emacs--workspace-containing (session-id)
  "Return the cached workspace struct listing SESSION-ID, or nil."
  (cl-find-if (lambda (ws)
                (member session-id
                        (dsh-protocol-workspace-session-ids ws)))
              dsh-emacs--workspaces))

(defun dsh-emacs--chat-cwd (session-id)
  "Directory of SESSION-ID: the session's `cwd' from session/list.
Falls back to the path of the workspace that accounts for the session
(a freshly created workspace session may not be in the session cache yet
but is already in `dsh-emacs--workspaces').  Returns nil when the session
is not known at all."
  (or (when-let* ((item (dsh-emacs--chat-session-item session-id)))
        (dsh-protocol-session-cwd item))
      (when-let* ((ws (dsh-emacs--workspace-containing session-id)))
        (dsh-protocol-workspace-path ws))))

(defun dsh-emacs--session-model-selection (session-id)
  "The cached `modelSelection' struct for SESSION-ID, or nil.
Reads the session row's decoded `modelSelection' projection (`lastUsed')
as a `dsh-protocol-model-selection' so business code reads
`provider'/'model'/'reasoning-effort' through accessors (the wire
`lastUsed' alist keys stay inside the protocol layer).  Nil when the row
is unknown or has no projection yet (fresh session before its first run)."
  (let ((item (dsh-emacs--chat-session-item session-id)))
    (when item
      (let ((selection (dsh-protocol-session-model-selection item)))
        (and selection
             (dsh-protocol--struct
              #'dsh-protocol-model-selection-p
              #'dsh-protocol-model-selection--from-alist selection))))))

(defun dsh-emacs--workspace-canonical-path (path)
  "Canonical directory form of PATH for workspace-path matching, or nil.
Mirrors the server's physical path resolution (`fs.realpath'): trailing
slashes, `..' segments and symlinks are resolved, so a project root
matches the workspace registered for it under any spelling."
  (when (and path (not (string-empty-p path)))
    (condition-case nil
        (directory-file-name (file-truename (expand-file-name path)))
      (error nil))))

(defun dsh-emacs--workspaces-by-path (dir workspaces)
  "Return all WORKSPACES whose canonical main directory matches DIR."
  (when-let* ((want (dsh-emacs--workspace-canonical-path dir)))
    (cl-loop for ws in workspaces
             when (equal want (dsh-emacs--workspace-canonical-path
                               (dsh-protocol-workspace-path ws)))
             collect ws)))

(defun dsh-emacs--workspace-for-session (session-id)
  "Return the workspace id SESSION-ID belongs to, or nil when ungrouped."
  (when-let* ((ws (dsh-emacs--workspace-containing session-id)))
    (dsh-protocol-workspace-workspace-id ws)))

(defun dsh-emacs--reorder-workspaces (ids)
  "Order cached workspaces by IDS and append unlisted rows in cache order."
  (let ((index (make-hash-table :test #'equal)))
    (dolist (workspace dsh-emacs--workspaces)
      (puthash (dsh-protocol-workspace-workspace-id workspace) workspace index))
    (setq dsh-emacs--workspaces
          (append (cl-loop for id in ids
                           for row = (gethash id index)
                           when row collect row and do (remhash id index))
                  (cl-loop for row in dsh-emacs--workspaces
                           when (gethash (dsh-protocol-workspace-workspace-id row)
                                         index)
                           collect row)))))

(defun dsh-emacs--normalize-archived (archived)
  "Normalize ARCHIVED (JSON array) into a hash table of session ids."
  (let ((table (make-hash-table :test 'equal)))
    (dolist (id (dsh-protocol--list archived))
      (puthash id t table))
    table))

(provide 'dsh-emacs-directory)

;;; dsh-emacs-directory.el ends here
